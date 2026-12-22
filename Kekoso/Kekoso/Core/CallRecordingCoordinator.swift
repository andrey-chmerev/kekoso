//
//  CallRecordingCoordinator.swift
//  Kekoso
//

import Combine
import Foundation
import os

/// Оркестратор записи созвона: хоткей → захват → очередь распознавания → лента реплик.
///
/// Стоит рядом с `DictationCoordinator` и намеренно ничего о нём не знает. Это два независимых
/// конвейера: диктовка превращает голос в текст под курсором прямо сейчас, запись созвона
/// сохраняет разговор целиком и расшифровывает его потом. Они делят ровно один ресурс —
/// движок распознавания, — и очередь уже умеет уступать его живой диктовке, поэтому
/// договариваться им больше не о чем (R13).
@MainActor
final class CallRecordingCoordinator: ObservableObject {
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "call-recording")

    private let capture: SystemAudioCapture
    let store: RecordingStoring
    @Published var speakerWork: UUID?
    let queue: TranscriptionQueue

    /// Плавающая панель — та же, что показывает диктовку. Необязательная: без неё запись
    /// работает по-прежнему, просто человек не увидит, что она пошла.
    ///
    /// Нужна ровно на старте и ровно затем, чтобы не врать. Между нажатием и первым сэмплом
    /// Core Audio поднимает устройство, и на Bluetooth-гарнитуре это занимает секунды — полем
    /// 2026-08-29 первый сэмпл пришёл через 12,3 с, и всё, что человек сказал за это время, в
    /// запись не попало. Панель показывает «подключаюсь», пока сэмплов нет, и переходит к
    /// записи, когда они пошли.
    private let panel: RecordingPanelPresenting?
    private let indicator: CallRecordingIndicatorPresenting?

    /// Идёт ли прямо сейчас диктовка. Панель у приложения одна, и отбирать её у живой диктовки
    /// ради подтверждения старта созвона нельзя: диктовка вставляет текст под курсор здесь и
    /// сейчас, а созвон пишется в файл и подождёт.
    private let isDictating: () -> Bool

    /// Задача, прячущая панель после того, как запись пошла.
    ///
    /// Хранится, чтобы отменить её на остановке: панель, спрятанная задним числом уже во время
    /// следующей диктовки, погасила бы чужую.
    private var panelDismissal: Task<Void, Never>?

    /// Сколько показывать панель после фактического старта записи.
    ///
    /// Две секунды: достаточно, чтобы человек увидел волну и понял, что его слышно, и мало,
    /// чтобы панель не висела поверх чужих окон весь созвон.
    private static let panelLingerAfterStart: Duration = .seconds(2)

    /// Чистка микрофонной дорожки от эха динамиков перед распознаванием. Необязательная: без неё
    /// запись работает по-прежнему, просто эхо отсеивается только по тексту (`CallTranscriptMergeLogic`).
    private let echoCanceller: EchoCancelling?

    /// Записи для раздела, свежие первыми.
    @Published var recordings: [CallRecording] = []

    /// Идёт ли запись прямо сейчас — по этому свойству меню-бар решает, показывать ли индикацию
    /// и пункт остановки.
    @Published private(set) var isRecording = false

    /// Сообщение, которое нужно показать человеку (тишина в системной дорожке, кончилось место,
    /// вынужденная остановка). Раздел и уведомления читают его отсюда.
    @Published var notice: String?

    /// Идущие расшифровки: что уже пришло и чего ещё ждём.
    private var pendingTranscripts: [UUID: PendingTranscription] = [:]

    /// Расшифровка записи в процессе.
    ///
    /// `expected` фиксируется **в момент постановки задач** и больше не пересчитывается. Раньше
    /// набор ожидаемых дорожек опрашивался с диска на каждом завершении — и любой файл,
    /// исчезнувший между постановкой и ответом очереди, подвешивал сборку ленты навсегда, оставляя
    /// запись в состоянии «Transcribing…» до конца времён (REV-2).
    private struct PendingTranscription {
        let expected: Set<RecordingTrack>
        var results: [RecordingTrack: [FileTranscriptSegment]?] = [:]

        var isComplete: Bool { Set(results.keys) == expected }
    }

    /// Показывали ли уже напоминание о согласии собеседников, и как отметить, что показали.
    ///
    /// Замыканиями, а не ссылкой на `AppPreferences`: координатору не нужны настройки целиком,
    /// ему нужен ответ на один вопрос — и тест может дать этот ответ, не поднимая `UserDefaults`.
    private let hasShownConsentReminder: () -> Bool
    private let markConsentReminderShown: () -> Void

    init(
        capture: SystemAudioCapture,
        store: RecordingStoring,
        queue: TranscriptionQueue,
        panel: RecordingPanelPresenting? = nil,
        indicator: CallRecordingIndicatorPresenting? = nil,
        isDictating: @escaping () -> Bool = { false },
        echoCanceller: EchoCancelling? = nil,
        hasShownConsentReminder: @escaping () -> Bool = { true },
        markConsentReminderShown: @escaping () -> Void = {}
    ) {
        self.capture = capture
        self.store = store
        self.queue = queue
        self.panel = panel
        self.indicator = indicator
        self.isDictating = isDictating
        self.echoCanceller = echoCanceller
        self.hasShownConsentReminder = hasShownConsentReminder
        self.markConsentReminderShown = markConsentReminderShown

        reload()
        recoverInterrupted()
        bindCaptureCallbacks()
    }

    // MARK: - Управление записью

    /// Один жест — и запуск, и остановка (R1).
    func toggle() {
        if isRecording {
            stop()
        } else {
            start()
        }
    }

    func start() {
        guard !isRecording else { return }

        do {
            let id = UUID()
            _ = try store.prepareFolder(for: id)
            // Идентификатор один на запись, и пути дорожек даёт хранилище: раньше захват
            // выдумывал собственный `UUID`, из-за чего аудио оставалось в одной папке, а описание
            // записи уезжало в другую — «Show in Finder» открывал пустоту, удаление не уносило
            // звук, а повторное распознавание не находило дорожек (REV-1, REV-4).
            let started = try capture.start(id: id) { [store] track in
                store.trackURL(for: id, track: track)
            }
            isRecording = true
            showPanel(phase: .connecting)

            // Напоминание, а не запрос разрешения: запись уже идёт. Приложение не может решать
            // за человека, что законно там, где он находится, — оно может напомнить, что это
            // его решение, и сделать это до конца разговора, а не после (R16, AC15).
            if CallRecordingNotices.shouldShowConsentReminder(hasShownBefore: hasShownConsentReminder()) {
                notice = CallRecordingNotices.consentReminder
                markConsentReminderShown()
            }

            // Запись сохраняется сразу, а не по остановке: если приложение упадёт посреди
            // созвона, на диске останется и аудио, и описание, по которому его видно в разделе.
            try store.save(CallRecording(
                id: started.id,
                startedAt: started.startedAt,
                duration: 0,
                state: .recording
            ))
            reload()
        } catch {
            logger.error("Не удалось начать запись созвона: \(String(describing: error))")
            capture.cancel()
            dismissPanel()
            indicator?.hide()
            notice = Localized.text("Kekoso could not start the recording.")
            isRecording = false
        }
    }

    func stop() {
        guard isRecording else { return }
        indicator?.hide()
        dismissPanel()

        guard let result = capture.stop() else {
            // Захват уже завершился сам (например, железо ушло из-под записи, и он закрылся
            // раньше, чем мы об этом узнали). Оставить `isRecording` поднятым значило бы навсегда
            // сломать переключатель: каждое следующее нажатие уходило бы в остановку и молча
            // ничего не делало (REV-5). Правда — у захвата.
            isRecording = false
            reload()
            return
        }
        isRecording = false

        guard CallRecordingLogic.isWorthKeeping(duration: result.duration) else {
            // Случайное нажатие: карточка с двумя секундами тишины человеку не нужна, а удалять
            // её руками — работа, которую он не просил.
            try? store.delete(id: result.id)
            reload()
            return
        }

        transcribe(result)
    }

    /// Распознать запись заново — например, после смены модели или правки словаря (R10, AC16).
    func retranscribe(id: UUID) {
        guard let recording = recordings.first(where: { $0.id == id }), !recording.state.isInProgress else { return }

        // Снять прежние задачи этой записи обязательно: очередь считает дублем задачу с тем же
        // источником **в любом состоянии**, включая давно завершённые. Без этого повторное
        // распознавание не выполняется вовсе — вместо работы очередь отдаёт кэшированный ответ,
        // а если он уже вытеснен из кэша, то и вовсе `.duplicate`, который выглядит как провал
        // дорожки. Полем 2026-08-29 это дало ленту из одной стороны разговора вместо двух.
        for job in queue.jobs where isJob(job, ofRecording: id) {
            queue.remove(job.id)
        }

        let urls = trackURLs(for: id)
        if urls.values.contains(where: { $0.pathExtension == "aac" }) {
            update(id: id) { $0.state = .transcribing(0) }
            prepareInterrupted(recording, urls: urls, retry: true)
            return
        }
        transcribe(CallRecordingResult(
            id: id, startedAt: recording.startedAt, duration: recording.duration, trackURLs: urls
        ))
    }

    /// Папка записи на диске — то, что открывает «Show in Finder». `nil`, если папки уже нет
    /// (человек удалил её мимо приложения): предлагать открыть несуществующее место нельзя.
    func folderURL(for id: UUID) -> URL? {
        let folder = store.trackURL(for: id, track: .system).deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }

    func delete(id: UUID) {
        // Незавершённая сборка ленты снимается вместе с записью: иначе результат распознавания,
        // пришедший уже после удаления, попытался бы дописать состояние в несуществующее описание.
        pendingTranscripts[id] = nil
        try? store.delete(id: id)
        reload()
    }

    /// Принадлежит ли задача очереди этой записи.
    private func isJob(_ job: TranscriptionJob, ofRecording id: UUID) -> Bool {
        guard case .recording(let jobRecordingID, _, _) = job.source else { return false }
        return jobRecordingID == id
    }

    // MARK: - Панель

    /// Показывает панель, если она сейчас свободна.
    private func showPanel(phase: RecordingPanelPhase) {
        guard let panel, !isDictating() else { return }
        panelDismissal?.cancel()
        panelDismissal = nil
        panel.showCall(phase: phase, level: capture.levelProvider)
    }

    /// Запись пошла: показать волну и убрать панель, дав человеку её увидеть.
    private func markCaptureBegan() {
        guard isRecording else { return }
        indicator?.show()
        guard let panel, !isDictating() else { return }
        panel.showCall(phase: .recording, level: capture.levelProvider)

        panelDismissal = Task { [weak self] in
            try? await Task.sleep(for: Self.panelLingerAfterStart)
            guard !Task.isCancelled else { return }
            // Диктовка могла начаться за эти две секунды и занять панель — гасить её чужую
            // панель нельзя.
            guard let self, !self.isDictating() else { return }
            panel.hide()
        }
    }

    /// Убирает панель и снимает отложенное скрытие.
    private func dismissPanel() {
        panelDismissal?.cancel()
        panelDismissal = nil
        guard let panel, !isDictating() else { return }
        panel.hide()
    }

    // MARK: - Распознавание

    private func transcribe(_ result: CallRecordingResult) {
        let tracks = CallRecordingLogic.tracksToTranscribe(from: result.trackURLs)
        guard !tracks.isEmpty else {
            update(id: result.id) { $0.state = .failed(Localized.text("Nothing was recorded.")) }
            return
        }

        pendingTranscripts[result.id] = PendingTranscription(expected: Set(tracks.map(\.0)))
        update(id: result.id) {
            $0.duration = result.duration
            $0.state = .transcribing(0)
        }

        guard let echoCanceller,
              let microphone = result.trackURLs[.microphone],
              let system = result.trackURLs[.system] else {
            enqueue(tracks, of: result.id)
            return
        }

        // Чистка идёт до постановки в очередь и в фоне: она считает спектры всей записи и на
        // часовом разговоре занимает десятки секунд. Держать на это время главный поток нельзя,
        // а откладывать распознавание на потом — можно: человек уже видит «Transcribing…», и
        // разница для него только в том, чьи слова окажутся в его репликах.
        let output = store.cleanedTrackURL(for: result.id, track: .microphone)
        let id = result.id
        Task.detached(priority: .utility) { [weak self] in
            let cleaned = echoCanceller.removeEcho(microphone: microphone, reference: system, output: output)
            await self?.enqueue(tracks, of: id, cleanedMicrophone: cleaned)
        }
    }

    /// Ставит дорожки в очередь, подменив микрофонную на очищенную, если чистка удалась.
    ///
    /// `nil` в `cleanedMicrophone` — не отказ, а «чистить было нечего или не вышло»: распознаётся
    /// исходная дорожка, как и до появления эхоподавителя.
    private func enqueue(_ tracks: [(RecordingTrack, URL)], of id: UUID, cleanedMicrophone: URL?) {
        enqueue(
            tracks.map { track, url in
                (track, track == .microphone ? (cleanedMicrophone ?? url) : url)
            },
            of: id
        )
    }

    /// Ставит дорожки записи в очередь распознавания.
    private func enqueue(_ tracks: [(RecordingTrack, URL)], of id: UUID) {
        for (track, url) in tracks {
            queue.enqueue(.recording(id: id, track: track, url: url)) { [weak self] completion in
                Task { @MainActor in
                    self?.finish(track: track, of: id, with: completion)
                }
            }
        }
    }

    /// Учитывает результат одной дорожки и, когда пришли обе, собирает ленту.
    private func finish(track: RecordingTrack, of id: UUID, with completion: TranscriptionCompletion) {
        guard var pending = pendingTranscripts[id] else { return }

        switch completion {
        case .finished(let transcript):
            pending.results[track] = transcript.segments.map(\.stored)
        case .failed, .cancelled, .duplicate:
            // Провал одной дорожки — не провал записи: вторая может дать половину разговора,
            // и она лучше, чем ничего.
            pending.results[track] = .some(nil)
        case .waitingForDictation:
            // Задача уступила движок живой диктовке и вернётся в очередь сама — итог ещё впереди.
            return
        }
        pendingTranscripts[id] = pending

        guard pending.isComplete else { return }
        pendingTranscripts[id] = nil
        // Двойная опциональность здесь содержательна: внешняя — «дорожки не было в записи»,
        // внутренняя — «дорожка была, но не распозналась». `flatMap` схлопывает обе в один
        // ответ «сегментов нет», который и нужен сборке ленты.
        applyOutcome(CallRecordingLogic.outcome(
            system: pending.results[.system].flatMap { $0 },
            microphone: pending.results[.microphone].flatMap { $0 },
            language: nil
        ), to: id)
    }

    private func applyOutcome(_ outcome: CallTranscriptionOutcome, to id: UUID) {
        switch outcome {
        case .ready(let lines, let language):
            update(id: id) {
                $0.lines = identified(lines, for: id)
                $0.language = language
                $0.state = .ready
            }
        case .failed(let reason):
            update(id: id) { $0.state = .failed(reason) }
        }
    }

    // MARK: - Состояние

    /// Дорожки записи, которые действительно есть на диске.
    private func trackURLs(for id: UUID) -> [RecordingTrack: URL] {
        var urls: [RecordingTrack: URL] = [:]
        for track in RecordingTrack.allCases {
            let url = store.trackURL(for: id, track: track)
            if FileManager.default.fileExists(atPath: url.path) {
                urls[track] = url
            }
        }
        return urls
    }

    private func update(id: UUID, _ change: (inout CallRecording) -> Void) {
        guard var recording = try? store.read(id: id) else { return }
        change(&recording)
        guard (try? store.save(recording)) != nil else { return }
        if let index = recordings.firstIndex(where: { $0.id == id }) {
            recordings[index] = recording
        } else { reload() }
    }

    private func reload() {
        recordings = RecordingsViewLogic.displayOrder((try? store.readAll()) ?? [])
    }

    /// Колбэки захвата — всё, что может случиться с записью помимо воли человека.
    private func bindCaptureCallbacks() {
        capture.onSystemAudioSilent = { [weak self] in
            Task { @MainActor in
                self?.notice = CallRecordingNotices.systemAudioSilent
            }
        }
        capture.onSystemAudioResumed = { [weak self] in
            Task { @MainActor in
                // Снимается только эта подсказка: остальные сообщения (кончилось место, ушло
                // устройство) к появлению звука отношения не имеют, и гасить их заодно значило бы
                // прятать от человека то, о чём он ещё не знает.
                if self?.notice == CallRecordingNotices.systemAudioSilent {
                    self?.notice = nil
                }
            }
        }
        capture.onStorageExhausted = { [weak self] in
            Task { @MainActor in
                self?.notice = Localized.text("The disk is almost full — the recording was stopped and saved.")
                self?.stop()
            }
        }
        capture.onUnexpectedFinish = { [weak self] reason in
            Task { @MainActor in
                self?.indicator?.hide()
                self?.dismissPanel()
                self?.isRecording = false
                self?.notice = reason
                self?.reload()
            }
        }
        capture.onCaptureBegan = { [weak self] delay in
            Task { @MainActor in
                guard let self else { return }
                self.markCaptureBegan()
                // Сообщение остаётся и при живой панели: человек мог не смотреть на экран, а
                // знать, сколько секунд разговора не записано, ему всё равно нужно.
                guard CallRecordingLogic.shouldReportStartDelay(delay) else { return }
                self.notice = CallRecordingNotices.startDelayed(bySeconds: delay)
            }
        }
        capture.onTrackLost = { [weak self] track in
            Task { @MainActor in
                self?.notice = track == .microphone
                    ? Localized.text("The microphone is gone — Kekoso keeps recording the other side.")
                    : Localized.text("System audio is gone — Kekoso keeps recording your microphone.")
            }
        }
    }
}

private extension CallRecordingCoordinator {
    /// Каналы завершения очереди не переживают перезапуск. Снимаем старые задачи,
    /// иначе они займут движок и не смогут передать результат в карточку.
    func recoverInterrupted() {
        for recording in recordings {
            guard let recovered = CallRecordingLogic.interruptedState(from: recording.state) else { continue }
            for job in queue.jobs where isJob(job, ofRecording: recording.id) {
                queue.remove(job.id)
            }
            logger.warning("recording \(recording.id, privacy: .public) was interrupted by a restart")
            let urls = trackURLs(for: recording.id)
            if recording.duration == 0, urls.values.contains(where: { $0.pathExtension == "aac" }) {
                prepareInterrupted(recording, urls: urls, retry: false)
            } else {
                update(id: recording.id) { $0.state = recovered }
            }
        }
    }

    /// На старте восстанавливаем только звук. Распознавание запускается по явному действию.
    func prepareInterrupted(_ recording: CallRecording, urls: [RecordingTrack: URL], retry: Bool) {
        Task { [weak self] in
            let audio = await Task.detached(priority: .utility) { await InterruptedCallAudio.recover(urls) }.value
            let id = recording.id
            guard let self, self.recordings.contains(where: { $0.id == id && $0.state.isInProgress }) else { return }
            if audio.tracks.isEmpty {
                self.update(id: id) { $0.state = .failed(Localized.text("No readable audio was found.")) }
            } else if retry {
                self.transcribe(CallRecordingResult(
                    id: id, startedAt: recording.startedAt, duration: audio.duration, trackURLs: audio.tracks
                ))
            } else {
                self.update(id: id) {
                    $0.duration = audio.duration
                    $0.state = .failed(Localized.text("Audio recovered. Choose Transcribe Again."))
                }
            }
        }
    }
}
