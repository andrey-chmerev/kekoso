//
//  ProcessTapRecorder.swift
//  Kekoso
//

import AudioToolbox
import CoreAudio
import Foundation
import os

/// Запись системного звука вместе с микрофоном через Core Audio process tap.
///
/// Схема, которую собирает этот тип, устроена так: на устройство вывода по умолчанию ставится
/// **тап** (копия всего, что играет система, за вычетом самого Kekoso), затем создаётся
/// приватное **агрегатное устройство**, в котором рядом живут этот тап и микрофон. Агрегат ведёт
/// оба источника от одних часов и сам компенсирует расхождение (`kAudioSubTapDriftCompensationKey`)
/// — именно ради этого он и нужен: у тапа и микрофона разные аппаратные часы, и за час созвона
/// независимые потоки разъезжаются.
///
/// Почему не ScreenCaptureKit, который умеет то же с macOS 13: он требует разрешения «Запись
/// экрана». Для приложения, которое продаёт приватность, это худшее из возможных требований —
/// решение и его цена записаны в research.md `call-recording`, Decision Log.
///
/// `nonisolated final class … @unchecked Sendable` со своей очередью — по тому же образцу, что
/// `SampleBufferRelay` и `CaptureBufferState`: Core Audio зовёт колбэки на своих потоках реального
/// времени, и `MainActor`-изолированный тип там недостижим.
nonisolated final class ProcessTapRecorder: SystemAudioCapture, @unchecked Sendable {
    /// Доступен расширениям, а не `private`: подъём железа (`+Device`) и запись дорожек
    /// (`+Writing`) жалуются на отказы Core Audio тем же журналом, что и сам жизненный цикл, —
    /// второй логгер на тип означал бы две категории на одну тему.
    let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "call-recording")

    /// Очередь, сериализующая жизненный цикл записи (создание и снос тапа, агрегата, файлов).
    /// Колбэки ввода-вывода на ней не исполняются — у них свой поток реального времени.
    /// Доступна расширениям: на ней же живёт слушатель смены устройства вывода
    /// (`ProcessTapRecorder+Recovery`), и второй очереди для него заводить нельзя — решения о
    /// пересборке обязаны идти в одном ряду с созданием и сносом.
    let lifecycleQueue = DispatchQueue(label: "app.kekoso.Kekoso.call-recording.lifecycle")

    /// UID микрофона, который войдёт в агрегат. `nil` — системный вход по умолчанию.
    ///
    /// Свойство, а не параметр `start`: выбор устройства человек делает в настройках задолго до
    /// созвона, и передавать его через каждый вызов означало бы, что о нём должен помнить и
    /// координатор, и хоткей, и меню-бар.
    var microphoneDeviceUID: String?

    var onSystemAudioSilent: (() -> Void)?
    var onSystemAudioResumed: (() -> Void)?
    var onTrackLost: ((RecordingTrack) -> Void)?
    var onCaptureBegan: ((TimeInterval) -> Void)?
    var onStorageExhausted: (() -> Void)?
    var onUnexpectedFinish: ((String) -> Void)?

    /// Очередь, на которой Core Audio зовёт колбэк ввода-вывода. Отдельная от `lifecycleQueue`:
    /// снос агрегата не должен ждать обработки буфера, а обработка буфера — сноса.
    let ioQueue = DispatchQueue(label: "app.kekoso.Kekoso.call-recording.io")

    /// Состояние идущей записи. Живёт под `lifecycleQueue`; читатели снаружи спрашивают
    /// `isRecording`, который снимает копию под той же очередью.
    private var active: ActiveRecording?
    /// Живёт на той же очереди. Новый старт возможен, когда предыдущие ресурсы освобождены.
    private var pendingCleanup: ProcessTapResources?
    private var cleanupRetry: DispatchWorkItem?

    /// Неслышимый сигнал, без которого тап не отдаёт буферов вовсе (`OutputKeepAlive`).
    /// Доступен расширениям: его перезаводит пересборка агрегата при смене устройства вывода.
    let keepAlive = OutputKeepAlive()

    /// Пиковый уровень последнего буфера — для индикатора. Обновляется из колбэка ввода-вывода,
    /// поэтому атомарен по построению: одно значение, записываемое одним потоком.
    private let level = OSAllocatedUnfairLock(initialState: Float(0))

    /// Не `lazy`: ленивое свойство несовместимо с `nonisolated`, а замыкание здесь настолько
    /// дёшево, что откладывать его создание нечего.
    private(set) var levelProvider: () -> Float = { 0 }

    var isRecording: Bool {
        lifecycleQueue.sync { active != nil }
    }

    init() {
        // Провайдер уровня замыкается на себя только после инициализации: до неё `self` ещё нет.
        levelProvider = { [weak self] in self?.level.withLock { $0 } ?? 0 }
    }

    // MARK: - Жизненный цикл записи

    func start(id: UUID, trackURL: @escaping (RecordingTrack) -> URL) throws -> CallRecordingSession {
        try lifecycleQueue.sync {
            guard active == nil else { throw SystemAudioCaptureError.alreadyRecording }
            guard cleanPendingResources() else { throw SystemAudioCaptureError.audioCleanupPending }

            let startupTimer = PhaseTimer()
            // До подъёма агрегата: тап не отдаёт ни одного буфера, пока на выводе тишина, и
            // микрофон в том же агрегате молчит вместе с ним (`OutputKeepAlive`).
            keepAlive.start()
            var resources = ProcessTapResources()
            let recording: ActiveRecording
            do {
                recording = try raiseDevice(id: id, trackURL: trackURL, resources: &resources)
            } catch {
                keepAlive.stop()
                releaseResources(resources)
                throw error
            }
            let layout = recording.session.layout
            let sampleRate = recording.session.sampleRate

            let ioTimer = PhaseTimer()
            do {
                try beginWriting(for: recording)
            } catch {
                // `teardown` ниже снимет и сигнал: он поднят до агрегата и обязан уйти вместе
                // с ним, иначе останется играть после несостоявшейся записи.
                // Файлы или ввод-вывод не поднялись — тап и агрегат обязаны уйти вместе с ними,
                // иначе останутся висеть устройства, которых человек не заводил.
                teardown(recording)
                throw error
            }
            recording.startupPhases.append(.init("io", ioTimer.elapsed))
            recording.startupElapsed = startupTimer.elapsed

            startWatchingOutputDevice(for: recording)
            active = recording

            logger.info("""
                Запись созвона начата: каналов системы \(layout.systemChannelCount), \
                микрофона \(layout.microphoneChannelCount), частота \(sampleRate) Гц
                """)
            return recording.session
        }
    }

    func stop() -> CallRecordingResult? {
        lifecycleQueue.sync { stopLocked() }
    }

    /// Останавливает запись, **уже находясь** на `lifecycleQueue`.
    ///
    /// Отдельный вход обязателен: слушатель смены устройства вывода работает на этой же очереди,
    /// и вызов `stop()` из него привёл бы к `sync` на собственной последовательной очереди —
    /// то есть к вечной блокировке ровно в тот момент, когда человек переключил наушники.
    func stopLocked() -> CallRecordingResult? {
        guard let recording = active else { return nil }
        teardown(recording)
        active = nil

        // Началом считается первый пришедший сэмпл, а не нажатие: между ними Core Audio
        // поднимает устройство, и на Bluetooth-гарнитуре это занимает секунды. Считать
        // длительность от нажатия значило бы записать в описание время, которого в файлах нет,
        // — и развести таймкоды ленты со звуком ровно на эту разницу (полем 2026-08-29: 34,9 с
        // в описании против 22,6 с звука).
        let began = recording.ioState.withLock { $0.firstBufferAt } ?? recording.session.startedAt
        return CallRecordingResult(
            id: recording.session.id,
            startedAt: began,
            duration: Date().timeIntervalSince(began),
            trackURLs: recording.trackURLs
        )
    }

    func cancel() {
        lifecycleQueue.sync {
            guard let recording = active else { return }
            teardown(recording)
            active = nil
        }
    }

    /// Сносит всё, что было поднято под запись.
    ///
    /// Порядок обратный сборке и обязателен: сначала останавливается ввод-вывод, затем исчезает
    /// агрегат, и только потом тап. Забытый агрегат человек увидит как чужое устройство в Audio
    /// MIDI Setup, забытый тап продолжит копировать системный звук впустую.
    private func teardown(_ recording: ActiveRecording) {
        keepAlive.stop()
        stopWatchingOutputDevice(for: recording)
        ioQueue.sync { recording.enabledIO = nil }
        releaseResources(recording.resources)
        // Файлы закрываются последними и синхронно: пока очередь записи не разобрала всё, что
        // приняла, отдавать наружу путь к файлу нельзя — распознавание начнётся на обрезанном.
        recording.writers.values.forEach { $0.close() }
        recording.writers = [:]
        level.withLock { $0 = 0 }
    }

    private func releaseResources(_ resources: ProcessTapResources) {
        pendingCleanup = resources
        if !cleanPendingResources() {
            scheduleCleanupRetry(remaining: 3)
        }
    }

    private func cleanPendingResources() -> Bool {
        guard var resources = pendingCleanup else { return true }
        let released = resources.releaseAggregate() && resources.releaseTap()
        pendingCleanup = released ? nil : resources
        if released {
            cleanupRetry?.cancel()
            cleanupRetry = nil
        }
        return released
    }

    private func scheduleCleanupRetry(remaining: Int) {
        guard remaining > 0 else { return }
        let retry = DispatchWorkItem { [weak self] in
            guard let self, !self.cleanPendingResources() else { return }
            self.scheduleCleanupRetry(remaining: remaining - 1)
        }
        cleanupRetry = retry
        lifecycleQueue.asyncAfter(deadline: .now() + .milliseconds(500), execute: retry)
    }

    func owns(_ recording: ActiveRecording) -> Bool {
        active === recording
    }

    /// Завершает запись, которую не удалось спасти, сохранив всё записанное.
    ///
    /// Именно завершает, а не отменяет: файлы дорожек к этому моменту содержат разговор, и
    /// выбрасывать их из-за того, что железо ушло на пятидесятой минуте, было бы худшим из
    /// возможных решений.
    func finishAfterFailedRecovery(_ recording: ActiveRecording, reason: String) {
        guard owns(recording) else { return }
        logger.error("Запись созвона завершена вынужденно: \(reason)")
        // `stopLocked`, а не `stop()`: сюда попадают с `lifecycleQueue` (слушатель устройства
        // вывода), и `sync` на своей же очереди означал бы вечную блокировку.
        _ = stopLocked()
        onUnexpectedFinish?(reason)
    }

    /// Пересобирает агрегат на новом выводе — тап и файлы остаются прежними.
    func rebuildAggregateDevice(for recording: ActiveRecording, outputUID: String) throws {
        let microphoneUID = microphoneDeviceUID ?? CoreAudioProperties.defaultInputDeviceUID()
        let hasMicrophone = recording.session.layout.microphoneChannelCount > 0
        let tapID = recording.resources.tapID
        try makeAggregate(
            tapID: tapID,
            outputUID: outputUID,
            microphoneUID: hasMicrophone ? microphoneUID : nil,
            deviceID: &recording.resources.aggregateID
        )
    }

    // MARK: - Наблюдение по ходу записи

    /// Учитывает, был ли в системной дорожке живой сигнал, и поднимает подсказку о разрешении,
    /// если тишина затянулась (`SystemAudioSilenceWatch`).
    func noteSystemSignal(_ containsSignal: Bool, for recording: ActiveRecording) {
        let elapsed = Date().timeIntervalSince(recording.session.startedAt)
        let decision = recording.ioState.withLock { state -> SystemAudioSilenceWatch.Decision in
            state.silenceWatch.note(containsSignal: containsSignal, elapsed: elapsed)
        }

        switch decision {
        case .none:
            return
        case .warn:
            logger.warning("Системная дорожка молчит — вероятно, не выдано разрешение")
            onSystemAudioSilent?()
        case .clearWarning:
            logger.info("Системный звук пошёл — подсказка о разрешении снимается")
            onSystemAudioResumed?()
        }
    }

    /// Отмечает, что ввод-вывод отдал первый сэмпл, и сообщает о задержке, если она заметна.
    ///
    /// Зовётся из аудиопотока, поэтому делает ровно одно дешёвое действие под замком, а всё
    /// остальное — лог и колбэк — уводит на очередь жизненного цикла.
    func noteFirstBuffer(for recording: ActiveRecording) {
        let now = Date()
        let isFirst = recording.ioState.withLock { state -> Bool in
            guard state.firstBufferAt == nil else { return false }
            state.firstBufferAt = now
            return true
        }
        guard isFirst else { return }

        let delay = now.timeIntervalSince(recording.session.startedAt)
        lifecycleQueue.async { [weak self] in
            guard let self, self.owns(recording) else { return }

            // `notice`, а не `info`: этот замер нужен уже после того, как человек пожаловался на
            // долгий старт, — а `info` до момента жалобы не доживает, он не пишется в постоянный
            // журнал. Разбивка по этапам показывает, чего именно стоило ожидание.
            let summary = TranscriptionTimingLogic.summary(
                label: "call-recording start",
                phases: recording.startupPhases + [
                    .init("firstSample", .seconds(delay) - recording.startupElapsed)
                ],
                total: .seconds(delay)
            )
            self.logger.notice("\(summary, privacy: .public)")

            if CallRecordingLogic.shouldReportStartDelay(delay) {
                self.logger.error("Запись созвона началась на \(delay) с позже нажатия")
            }
            self.onCaptureBegan?(delay)
        }
    }

    /// Обновляет уровень для индикатора.
    func updateLevel(_ value: Float) {
        level.withLock { $0 = value }
    }

    /// Периодические проверки записи: место на диске и здоровье дорожек.
    ///
    /// **Всё, что здесь происходит, обязано быть редким и уходить с аудиопотока.** Вызывается из
    /// колбэка Core Audio, то есть десятки раз в секунду; поход в файловую систему, обход
    /// писателей и тем более снос ввода-вывода на этом потоке означают потерянные сэмплы, а в
    /// худшем случае — снос IOProc изнутри самого IOProc (REV-9, REV-10). Поэтому: расписание
    /// решает, делать ли что-то вообще, а сама работа уезжает на `lifecycleQueue`.
    func runPeriodicChecks(for recording: ActiveRecording) {
        let now = Date()
        let due = recording.ioState.withLock { state -> Bool in
            guard RecordingWriteLogic.shouldCheckFreeSpace(
                elapsedSinceLastCheck: now.timeIntervalSince(state.lastStorageCheck)
            ) else { return false }
            state.lastStorageCheck = now
            return true
        }
        guard due else { return }

        lifecycleQueue.async { [weak self] in
            self?.performPeriodicChecks(for: recording)
        }
    }

    /// Сами проверки — уже вне аудиопотока.
    ///
    /// Первым делом проверяется, что запись всё ещё та же: между решением «пора» в аудиопотоке и
    /// исполнением на этой очереди запись могла закончиться, и тогда отложенная проверка
    /// пожаловалась бы человеку на диск или на потерянную дорожку уже остановленной записи
    /// (REV-12).
    private func performPeriodicChecks(for recording: ActiveRecording) {
        guard active === recording else { return }

        checkTrackHealth(for: recording)

        let capacity = try? recording.trackURL(.system)
            .deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityKey])
            .volumeAvailableCapacity
        let free = capacity.flatMap { $0 }.map(Int64.init)
        guard RecordingWriteLogic.shouldStopForStorage(freeBytes: free) else { return }

        logger.error("На диске кончается место — запись созвона останавливается")
        onStorageExhausted?()
    }

    /// Проверяет, жива ли ещё каждая дорожка.
    ///
    /// Единственный доступный признак «дорожка умерла» — её писатель, которому файловая система
    /// отказала: устройство исчезло, файл стал недоступен, диск отвалился (REV-3).
    ///
    /// Зовётся только с `lifecycleQueue` и только по расписанию: внутри — обход писателей,
    /// закрытие файла (а оно ждёт, пока очередь записи допишет принятое) и, в пределе, остановка
    /// всей записи. Ни одному из этих действий не место в колбэке реального времени.
    private func checkTrackHealth(for recording: ActiveRecording) {
        let dead = recording.writers.filter { $0.value.hasFailed }.map(\.key)
        for track in dead {
            handleTrackLost(track, for: recording)
        }
    }
}
