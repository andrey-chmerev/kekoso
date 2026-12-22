//
//  MicrophoneCapture.swift
//  Kekoso
//

import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import os

/// Реализация `AudioCapture` на `AVCaptureSession` + `AVCaptureDeviceInput` +
/// `AVCaptureAudioDataOutput` — замена прежнего бэкенда на `AVAudioEngine`/`installTap`.
/// Смена бэкенда была нужна как раз ради этого: `AVAudioEngine` не даёт надёжно
/// маршрутизировать вход (см. `AudioCapture.nextSessionInputDevice()`), а `AVCaptureSession`
/// это умеет штатно, поэтому выбор устройства (`selectInputDevice(uid:)`) реализован здесь.
///
/// Конвейер данных: `captureOutput(_:didOutput:from:)` в `SampleBufferRelay` ниже →
/// разбор `CMSampleBuffer` в чередующиеся Float32-сэмплы →
/// `CaptureSessionLogic.downmixInterleavedToMono` (по фактическому числу каналов устройства,
/// не по угаданному моно, одним проходом без промежуточных массивов) →
/// `CaptureBufferState.record`.
/// Ресемплинг в 16 кГц больше не делается вручную: `output.audioSettings` заказывает нужную
/// частоту дискретизации напрямую у `AVCaptureAudioDataOutput` (`CaptureSessionLogic
/// .audioSettings()`), и прежний кеш конвертера из `AudioThreadState.swift` за ненадобностью
/// убран целиком.
///
/// **Две очереди, не одна.** `sessionQueue` — конфигурация сессии и `startRunning`/
/// `stopRunning`; `audioQueue` — доставка сэмплов делегату. Смешивать их нельзя: `startRunning`
/// — блокирующий вызов (по документации Apple, «any calls that affect the underlying hardware
/// configuration are blocking calls»), а делегат обязан оставаться быстрым — если его очередь
/// занята, SDK **молча** отбрасывает опоздавшие сэмплы, без единой ошибки. `startRunning()`
/// вдобавок никогда не вызывается на главном потоке: 45–90 мс блокировки ровно в момент
/// отрисовки панели записи — это гарантированный пропуск нескольких кадров анимации.
///
/// **Маршрутизация входа.** `selectedDeviceUID` — единственный источник истины, и живёт на
/// `MainActor` (не `nonisolated(unsafe)`, в отличие от состояния самой сессии): значение
/// читается один раз перед каждым обращением к `sessionQueue` и передаётся туда снимком —
/// параметром замыкания, а не общей мутируемой переменной, чтобы `sessionQueue` никогда не
/// читала актор-изолированное состояние напрямую. Фактическая пересборка входа
/// (`ensureInputMatchesSelection`) исполняется целиком на `sessionQueue`, никогда не
/// одновременно со `startRunning`/`stopRunning` — оба вызова сериализованы той же очередью — и
/// никогда, пока сессия уже запущена (AC7): смена вступает в силу только со следующей сессии,
/// текущая запись не прерывается и не переключается на лету.
///
/// **Дебаунс быстрых переключений (AC13).** `selectInputDevice(uid:)` может звать пользователь,
/// щёлкающий по списку устройств быстрее, чем поднимается захват. Каждый вызов дёшево обновляет
/// источник истины, но дорогая часть — пересборка `AVCaptureDeviceInput` — откладывается на
/// окно дебаунса (`InputSelectionDebouncer`, правило окна — общий `DebounceWindow`) и
/// применяется только один раз к моменту его истечения, причём всегда к ПОСЛЕДНЕМУ
/// запрошенному устройству: промежуточные клики не порождают собственных пересборок графа.
///
/// **Деградация без забывания (R9, AC4).** Явно выбранного устройства может не быть в системе
/// прямо сейчас (AirPods в кейсе). Запись всё равно начинается — на системном умолчании, —
/// а сохранённый `selectedDeviceUID` не сбрасывается: устройство вернётся, и следующая запись
/// снова пойдёт с него. Сам резолв — в отдельном `CaptureDeviceResolver.swift` (там же фолбэк
/// на CoreAudio при промахе `AVCaptureDevice`, FB19024508 — открытый баг Apple).
///
/// **R10.** Приложение никогда не пишет `kAudioHardwarePropertyDefaultInputDevice` — маршрутизация
/// живёт целиком внутри `AVCaptureSession` этого процесса и не трогает системный выбор входа.
///
/// Приёмник сэмплов вынесен в отдельный класс `SampleBufferRelay` — `captureOutput` зовётся
/// AVFoundation синхронно на `audioQueue`, это не async-контекст, и достучаться оттуда до
/// `MainActor`-изолированного `MicrophoneCapture` напрямую нельзя. По той же причине, что и
/// `CaptureBufferState`/`NotificationObserverToken` в `AudioThreadState.swift`, реле живёт вне
/// изоляции актора.
///
/// Микрофон не остаётся тёплым между записями: `stop()` и `cancel()` всегда останавливают
/// сессию (`stopRunning()`) — индикатор записи в Control Center должен гаснуть, приватность и
/// есть главное обещание продукта.
///
/// **Живой список устройств (R8, AC14).** Подписка на `AudioDeviceWatcher.updates` (см. `init`)
/// живёт весь срок жизни объекта и переотдаётся в `deviceListChanges` — экран выбора устройства
/// видит подключение/отключение и перезапуск `coreaudiod` без переоткрытия. Сам
/// `AudioDeviceWatcher` не трогаем — дебаунс и переподписка после HAL-рестарта уже в нём.
///
/// **Восстановление после отвала входа посреди записи (R11, AC6).** Единственный канал ошибок
/// посреди уже идущей записи — `AVCaptureSessionRuntimeError` (`observeRuntimeErrors()`);
/// `handleRuntimeError` не сдаётся сразу, а пробует `rebuildAndStartSession` несколько раз с
/// паузой между попытками через `recoveryCoordinator` (число попыток и пауза — в
/// `AudioDeviceLogic`, сам цикл — в `SessionRecoveryLogic`/`SessionRecoveryCoordinator.swift`),
/// так временный сбой (BLE-моргание AirPods) не обрывает запись. Оба исхода не молчаливы
/// (`onDeviceChange`), а накопленные сэмплы остаются доступны через `stop()`.
@MainActor
final class MicrophoneCapture: AudioCapture {
    /// Конфигурация сессии и `startRunning`/`stopRunning` — сериализованы через эту очередь,
    /// отдельную от `audioQueue` (Pitfall 2). Апробированный Apple-паттерн для `AVCaptureSession`.
    let sessionQueue = DispatchQueue(label: "app.kekoso.Kekoso.audio.session")

    /// Доставка сэмплов делегату — своя очередь, не главная (Pitfall 1 и 3).
    let audioQueue = DispatchQueue(label: "app.kekoso.Kekoso.audio.samples")

    /// `AVCaptureSession` по архитектуре Apple безопасен для доступа с выделенной
    /// последовательной очереди (`sessionQueue`), а не с `MainActor` — поэтому
    /// `nonisolated(unsafe)`, а не изоляция актором. Мутирующие вызовы (`beginConfiguration`,
    /// `startRunning`, `stopRunning`) всегда идут через `sessionQueue`, никогда напрямую.
    nonisolated(unsafe) let session = AVCaptureSession()
    nonisolated(unsafe) let output = AVCaptureAudioDataOutput()

    /// Мутируется только внутри блоков, исполняемых на `sessionQueue` — сериальность очереди
    /// и есть защита, отдельной блокировки не требуется. Гейтит только настройку ВЫХОДА —
    /// вход настраивается отдельно, `ensureInputMatchesSelection`, и не только один раз (см.
    /// ниже, маршрутизация входа).
    nonisolated(unsafe) var isSessionConfigured = false

    /// Фактически подключённый к сессии вход. `nil` до первой удачной конфигурации или если
    /// резолвить устройство не удалось вовсе. Мутируется только на `sessionQueue`, как и
    /// `isSessionConfigured` — тем же порядком, тем же обоснованием.
    nonisolated(unsafe) var attachedInput: AVCaptureDeviceInput?

    /// Дебаунс применения выбора устройства (AC13) — состояние цикла вынесено отдельным типом
    /// (`InputSelectionDebouncer.swift`), как и цикл восстановления рядом. Зовётся только с
    /// `sessionQueue`.
    private nonisolated let selectionDebouncer = InputSelectionDebouncer()

    nonisolated let state: CaptureBufferState
    nonisolated let relay: SampleBufferRelay
    nonisolated let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "audio")

    let levelProvider: () -> Float
    var onMicrophoneLive: (() -> Void)?
    var onAudioFlowing: (() -> Void)?
    var onDeviceChange: ((DeviceChangeOutcome) -> Void)?
    var onUnusableInputFormat: ((AudioCaptureError) -> Void)?

    /// Поток снимков списка устройств ввода. Основной источник — подписка на `deviceWatcher
    /// .updates` (см. `init`), R8/AC14. `selectInputDevice(uid:)` дополнительно публикует
    /// значение сразу по факту смены выбора, не дожидаясь дебаунса наблюдателя.
    let deviceListChanges: AsyncStream<[AudioInputDevice]>
    private var deviceListContinuation: AsyncStream<[AudioInputDevice]>.Continuation?

    /// Наблюдатель за живым списком устройств — источник `deviceListChanges` (R8, AC14), живёт
    /// весь срок жизни `MicrophoneCapture`. `nonisolated let`, как `state`/`relay` выше.
    private nonisolated let deviceWatcher = AudioDeviceWatcher()

    /// Задача, вычитывающая `deviceWatcher.updates` (см. `init`) — хранится, чтобы не быть
    /// освобождённой раньше времени.
    nonisolated(unsafe) var deviceWatcherTask: Task<Void, Never>?

    /// Счётчик попыток и пауза восстановления сессии после `AVCaptureSessionRuntimeError` (R11,
    /// AC6) — вынесены отдельным типом (`SessionRecoveryCoordinator.swift`). Мутируется только
    /// на `sessionQueue`, как и `attachedInput` рядом.
    nonisolated let recoveryCoordinator = SessionRecoveryCoordinator()

    /// Явно выбранный пользователем UID устройства ввода. `nil` — системное умолчание.
    /// Источник истины живёт на `MainActor` (не `nonisolated(unsafe)`): `sessionQueue` его
    /// никогда не читает напрямую — только снимком-параметром, переданным при постановке в
    /// очередь (см. `prepare()`/`start()`/`selectInputDevice(uid:)`). `private(set)`, а не
    /// `private`, — тесты читают значение через `@testable import`, не имея доступа к живому
    /// железу, чтобы проверить, что деградация на отсутствующее устройство не стирает выбор.
    private(set) var selectedDeviceUID: String?

    let runtimeErrorObserver = NotificationObserverToken()

    /// `private(set)`, а не `private` — тесты читают значение через `@testable import`, как и
    /// `selectedDeviceUID` выше, чтобы проверить `cancel(session:)` (REV-3) без гонки с живым
    /// железом: matching-сессия действительно останавливает запись, чужая — нет.
    private(set) var isCapturing = false

    /// Флаг взаимного исключения с экраном пробы микрофона — см. `AudioCapture`. Хранится
    /// здесь, а не в экране: захват — единственное, что видят оба потребителя сразу.
    var isReservedByProbe = false

    private var isStarting = false

    /// Id сессии, активной прямо сейчас. `nil`, когда ничего не пишется. Источник правды для
    /// `cancel(session:)` (REV-3) — сравнение целиком на `MainActor`, без обращения к
    /// `sessionQueue`, поэтому гонок с постановкой в очередь не бывает.
    private var activeSessionID: UUID?

    /// Устройство, на котором фактически идёт активная сессия, — то же, что уехало в
    /// `AudioSession.appliedDevice`. `nil`, когда записи нет. Отличается от резолва текущего
    /// выбора: смена выбора во время записи применяется только к следующей сессии (AC7), и
    /// во время записи эти два ответа законно расходятся (REV-34).
    var activeDevice: AudioInputDevice?

    init() {
        var capturedDeviceListContinuation: AsyncStream<[AudioInputDevice]>.Continuation?
        deviceListChanges = AsyncStream { continuation in
            capturedDeviceListContinuation = continuation
        }
        deviceListContinuation = capturedDeviceListContinuation

        let state = CaptureBufferState()
        self.state = state
        self.levelProvider = { state.currentLevel() }
        self.relay = SampleBufferRelay(state: state, logger: logger)

        // Колбэки ставятся сразу после конструирования реле — до того, как делегат вообще
        // может быть подключён к `AVCaptureAudioDataOutput` (это происходит только внутри
        // `configureSessionIfNeeded()`), поэтому конкурентной записи/чтения тут не бывает.
        relay.onAudioFlowing = { [weak self] in
            Task { @MainActor in
                self?.onAudioFlowing?()
            }
        }
        relay.onMicrophoneLive = { [weak self] in
            Task { @MainActor in
                self?.onMicrophoneLive?()
            }
        }
        relay.onUnusableFormat = { [weak self] error in
            Task { @MainActor in
                self?.onUnusableInputFormat?(error)
            }
        }

        observeRuntimeErrors()

        // Подписывает `deviceListChanges` на живой список устройств (R8, AC14). `Task { ... }`
        // внутри `init()` MainActor-класса наследует его изоляцию (SE-0338), поэтому
        // `deviceListContinuation` читается без пересечения границы актора.
        let watcher = deviceWatcher
        deviceWatcherTask = Task { [weak self] in
            for await devices in watcher.updates {
                self?.deviceListContinuation?.yield(devices)
            }
        }
    }

    /// Настраивает `AVCaptureSession` заранее — добавляет вход и выход, но НЕ запускает её
    /// (`startRunning()` не вызывается): индикатор записи не загорается. Конфигурация уходит на
    /// `sessionQueue`, а не выполняется на месте вызова. `selectedDeviceUID` читается здесь же,
    /// на `MainActor`, и передаётся снимком — `sessionQueue` его напрямую не трогает.
    func prepare() {
        let desiredUID = selectedDeviceUID
        sessionQueue.async { [weak self] in
            self?.configureSessionIfNeeded(desiredUID: desiredUID)
        }
    }

    /// Открывает микрофон и запускает `AVCaptureSession`.
    ///
    /// Бросает `AudioCaptureError.sessionFailedToStart(reason:)`, если ни для одного устройства
    /// ввода не удалось получить рабочий `AVCaptureDeviceInput` — раньше в этом случае сессия
    /// молча стартовала пустой (без входа) и не отдавала ни одного буфера без единой ошибки;
    /// теперь это явный, синхронный отказ вместо тихого отказа.
    func start() async throws -> AudioSession {
        // Повторный вход недопустим по той же причине, что и у прежнего бэкенда: два
        // перекрывающихся запуска рискуют остановить сессию друг друга ровно между `stop` и
        // `start`, и микрофон останется закрытым.
        guard !isStarting else { throw AudioCaptureError.alreadyStarting }
        isStarting = true
        defer { isStarting = false }

        let sessionID = UUID()
        let desiredUID = selectedDeviceUID
        // Pitfall 3: `startRunning()` синхронно блокирует поток на 45–90 мс — на главном потоке
        // это гарантированный пропуск нескольких кадров ровно в момент отрисовки панели записи.
        // Уходим на `sessionQueue` и дожидаемся завершения вызова, прежде чем отдать `AudioSession`.
        typealias StartOutcome = (failure: AudioCaptureError?, appliedDeviceUID: String?)
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<StartOutcome, Never>) in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: (nil, nil))
                    return
                }
                // REV-4: сброс буфера идёт на этой же сериальной очереди, а не с `MainActor` до
                // постановки в очередь — тогда порядок с предыдущим `cancel()`/`stop()`
                // (тоже на `sessionQueue`) гарантирует сама очередь (FIFO), без гонки с
                // делегатом, который до фактической остановки ещё может дописывать сэмплы.
                self.state.reset()
                self.configureSessionIfNeeded(desiredUID: desiredUID)
                // Проверяются оба конца конвейера: сессия без выхода стартует так же успешно и
                // так же не отдаёт ни одного буфера, как сессия без входа (REV-32).
                if let reason = CaptureSessionLogic.startFailureReason(
                    hasInput: self.attachedInput != nil,
                    hasOutput: self.session.outputs.contains(where: { $0 === self.output })
                ) {
                    continuation.resume(returning: (.sessionFailedToStart(reason: reason), nil))
                    return
                }
                self.startRunningAcceptingBuffers()
                continuation.resume(returning: (nil, self.attachedInput?.device.uniqueID))
            }
        }

        if let failure = outcome.failure {
            throw failure
        }

        // REV-2 (AC4): фактически применённое устройство может отличаться от запрошенного —
        // деградация на системное умолчание, когда искомого сейчас нет в системе. Подмена не
        // должна остаться незамеченной: она едет вместе с `AudioSession`, а показывает её уже
        // вызывающий код (у него есть экран, здесь — только факт).
        let appliedDevice = outcome.appliedDeviceUID.flatMap { uid in
            AudioDeviceRegistry.inputDevices().first { $0.uid == uid }
        }
        let deviceWasSubstituted = AudioCaptureLogic.isSubstituted(
            requestedUID: desiredUID,
            appliedUID: appliedDevice?.uid
        )

        isCapturing = true
        activeSessionID = sessionID
        activeDevice = appliedDevice
        logger.info("capture started")
        return AudioSession(
            id: sessionID,
            startedAt: Date(),
            appliedDevice: appliedDevice,
            deviceWasSubstituted: deviceWasSubstituted
        )
    }

    /// Останавливает захват и отдаёт накопленные сэмплы в 16 кГц моно Float32.
    /// Останавливает `AVCaptureSession` — микрофон не остаётся горячим между записями (R7, AC8).
    /// `recoveryCoordinator.cancelPending()` — незавершённый цикл восстановления (R11, AC6) не
    /// должен пережить явную остановку и поднять сессию заново уже после команды пользователя.
    func stop() async -> [Float] {
        isCapturing = false
        activeSessionID = nil
        activeDevice = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                self?.recoveryCoordinator.cancelPending()
                self?.stopRunningAndDrainDelivery()
                continuation.resume()
            }
        }
        return state.takeSamples()
    }

    /// Отменяет текущую запись без возврата сэмплов и останавливает сессию. См. `stop()`.
    ///
    /// Порядок «сессия остановлена → сэмплы выброшены» — целиком на `sessionQueue`, одним
    /// блоком (REV-4). Раньше `takeSamples()` шёл синхронно на `MainActor` ДО фактической
    /// остановки — `stopRunning()` только ставился в очередь, а делегат (`SampleBufferRelay`)
    /// не проверяет `isCapturing` и продолжает дописывать сэмплы, пока сессия физически жива.
    /// Окно — десятки миллисекунд (`startRunning`-класса вызовы блокируют на 45–90 мс), и
    /// быстрое «отменил → сразу начал снова» примешивало хвост отменённой записи к новой:
    /// `start()` сбрасывает буфер на этой же очереди (см. там), но ПОСЛЕ того, как этот блок
    /// в неё встанет — FIFO серийной очереди этого достаточно. `cancel()` остаётся синхронным
    /// по протоколу: ждать здесь завершения блокирующего `stopRunning()` с главного потока
    /// нельзя, поэтому остановка и выброс сэмплов не разрываются между акторами, а идут одним
    /// fire-and-forget блоком.
    func cancel() {
        isCapturing = false
        activeSessionID = nil
        activeDevice = nil
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.recoveryCoordinator.cancelPending()
            self.stopRunningAndDrainDelivery()
            _ = self.state.takeSamples()
        }
    }

    /// Отменяет запись, только если она принадлежит переданной сессии. См. `AudioCapture
    /// .cancel(session:)` — контракт и обоснование (REV-3) там же. Сравнение — целиком на
    /// `MainActor`, до похода на `sessionQueue`, так что гонок с постановкой в очередь нет:
    /// либо сессия ещё активна и совпадает (и тогда `cancel()` — уже проверенный путь выше),
    /// либо нет, и вызов — no-op.
    func cancel(session: AudioSession) {
        guard activeSessionID == session.id else { return }
        cancel()
    }

    // MARK: - Устройства ввода

    /// Устройство, на котором идёт запись прямо сейчас. См. `AudioCapture.activeInputDevice()`.
    /// Отдаётся факт, зафиксированный при старте сессии, а не свежий резолв выбора: во время
    /// записи выбор мог уже смениться, но применится он только к следующей сессии (AC7).
    func activeInputDevice() -> AudioInputDevice? {
        activeDevice
    }

    /// Устройство, с которого начнётся следующая сессия, — резолв явного выбора с учётом
    /// деградации (см. `AudioCapture.nextSessionInputDevice()`). Целиком на `MainActor`:
    /// `selectedDeviceUID` здесь же и живёт, `sessionQueue` не трогается.
    func nextSessionInputDevice() -> AudioInputDevice? {
        AudioDeviceLogic.resolveSelection(storedUID: selectedDeviceUID, available: AudioDeviceRegistry.inputDevices())
    }

    /// Устройства ввода, доступные прямо сейчас — снимок CoreAudio HAL, тот же источник, что
    /// использует остальной слой устройств (`AudioDeviceLogic`, `AudioDeviceWatcher`).
    func availableInputDevices() -> [AudioInputDevice] {
        AudioDeviceRegistry.inputDevices()
    }

    /// Применяет выбор устройства ввода. См. `AudioCapture.selectInputDevice(uid:)` — контракт
    /// и обоснование деградации там же.
    ///
    /// Бросает `deviceSelectionFailed(uid:)` только в вырожденном случае, когда резолвить не во
    /// что вообще (в системе нет ни искомого устройства, ни системного умолчания как деградации,
    /// т. е. входных устройств нет вовсе). Устройство, которого сейчас нет, но система в
    /// принципе способна деградировать на умолчание, — это НЕ ошибка (R9, AC4): выбор
    /// принимается и сохраняется, а деградация происходит на резолве при следующей сессии.
    func selectInputDevice(uid: String?) throws {
        if let uid {
            let available = AudioDeviceRegistry.inputDevices()
            guard AudioDeviceLogic.resolveSelection(storedUID: uid, available: available) != nil else {
                throw AudioCaptureError.deviceSelectionFailed(uid: uid)
            }
        }

        selectedDeviceUID = uid

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.selectionDebouncer.request(uid: uid, queue: self.sessionQueue) { [weak self] pendingUID in
                self?.ensureInputMatchesSelection(desiredUID: pendingUID)
            }
        }

        // Публикуем сразу же, не дожидаясь дебаунса `deviceWatcher` (см. `deviceListChanges`
        // выше) — мгновенный отклик на собственное действие пользователя.
        deviceListContinuation?.yield(AudioDeviceRegistry.inputDevices())
    }

    /// Передаёт итог восстановления через `onDeviceChange` — молчаливого исхода не бывает (R11).
    /// `isCapturing` гасится только при отказе: успех продолжает ту же запись, а не новую.
    func reportRecoveryOutcome(_ outcome: DeviceChangeOutcome) {
        switch outcome {
        case .failed:
            isCapturing = false
            activeDevice = nil
        case .resumed:
            // Восстановление пересобрало вход по тому же самому выбору — значит фактическое
            // устройство сессии теперь то, во что этот выбор резолвится сейчас. Оставить
            // прежнее значило бы отвечать про устройство, которого в записи уже нет.
            activeDevice = nextSessionInputDevice()
        }
        onDeviceChange?(outcome)
    }
}
