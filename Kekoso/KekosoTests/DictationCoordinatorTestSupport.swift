//
//  DictationCoordinatorTestSupport.swift
//  KekosoTests
//

import AppKit
import Foundation
@testable import Kekoso

// Стенд и подменённые подсистемы для `DictationCoordinatorTests` — вынесены в отдельный файл,
// чтобы сами тесты оставались короткими и читались как список сценариев, а не терялись среди
// вспомогательного кода.

// MARK: - Стенд

/// Собранный конвейер на подменённых подсистемах плюс доступ к их журналам.
@MainActor
final class Rig {
    let log = CallLog()
    let hotkey = MockHotkeyMonitor()
    let capture: MockAudioCapture
    let engine = MockASREngine()
    let delivery: MockTextDelivery
    let history: MockTranscriptStore
    let panel = MockRecordingPanel()
    let appState = AppState()
    let sounds = MockSoundEffectPlayer()

    /// Замыкания конвейера пишут сюда. Через ссылочные ящики, а не через свойства стенда:
    /// захватить `self` в замыкании, которым инициализируется последнее хранимое свойство,
    /// Swift не даёт.
    private let notificationsBox = Box<[String]>([])
    private let announcementsBox = Box<[String]>([])

    let coordinator: DictationCoordinator

    var notifications: [String] { notificationsBox.value }
    /// Сообщения об исходе шага перевода (`announce`) — отдельно от `notifications` (`notify`).
    var announcements: [String] { announcementsBox.value }

    /// `translator`/`translationReadiness` — `nil` по умолчанию, как и в самом координаторе:
    /// большинству сценариев (обычная диктовка) перевод не нужен вовсе. `postProcessor` — `nil`
    /// значит настоящий `TextPostProcessor()` (как и в координаторе); параметр существует ради
    /// AC15 — проверки, что постобработка идёт до перевода (`SpyPostProcessor` в тестах).
    init(
        translator: TextTranslating? = nil,
        translationReadiness: (@MainActor () -> TranslationReadiness)? = nil,
        postProcessor: TextPostProcessing? = nil
    ) {
        let log = self.log
        capture = MockAudioCapture(log: log)
        delivery = MockTextDelivery(log: log)
        history = MockTranscriptStore(log: log)

        let notificationsBox = self.notificationsBox
        let announcementsBox = self.announcementsBox
        coordinator = DictationCoordinator(
            hotkey: hotkey,
            capture: capture,
            engine: engine,
            delivery: delivery,
            postProcessor: postProcessor ?? TextPostProcessor(),
            history: history,
            panel: panel,
            appState: appState,
            sounds: sounds,
            notify: { notificationsBox.value.append($0) },
            translator: translator,
            translationReadiness: translationReadiness ?? { .notConfigured },
            announce: { announcementsBox.value.append($0) }
        )
    }
}

/// Плеер звуков, который ничего не проигрывает, а только записывает, о чём его просили.
@MainActor
final class MockSoundEffectPlayer: SoundEffectPlaying {
    private(set) var cues: [SoundEffectCue] = []

    nonisolated init() {}

    func play(_ cue: SoundEffectCue) {
        cues.append(cue)
    }
}

/// Ссылочный ящик для значения, которое пишут замыкания стенда.
nonisolated final class Box<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// Общий журнал вызовов — нужен, чтобы проверять порядок между подсистемами.
nonisolated final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var entries: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ entry: String) {
        lock.lock()
        storage.append(entry)
        lock.unlock()
    }
}

nonisolated final class MockHotkeyMonitor: HotkeyMonitor {
    var onPressStart: ((ShortcutAction) -> Bool)?
    var onPressEnd: (() -> Void)?
    var onCancel: (() -> Void)?

    /// Запись созвона идёт мимо конвейера диктовки, поэтому в тестах координатора этот колбэк
    /// никто не дёргает. Свойство существует ради соответствия протоколу — и ради того, чтобы
    /// его случайный вызов из диктовки был виден как ошибка компиляции, а не как тишина.
    var onCallRecordingToggle: (() -> Void)?
    private(set) var startCallCount = 0

    func start() throws { startCallCount += 1 }
    func healthCheck() {}

    /// Имитирует нажатие хоткея заданным действием (R12) и возвращает, принял ли координатор
    /// старт (REV-19) — `true`, если колбэк не установлен (тесты, которым отказ безразличен).
    @discardableResult
    @MainActor
    func pressStart(_ action: ShortcutAction = .toggleRecording) -> Bool {
        onPressStart?(action) ?? true
    }

    /// Пустая реализация намеренно: `AppEnvironment.hotkey` — конкретный `EventTapHotkeyMonitor`,
    /// а не протокол (см. `AppEnvironmentRecordingControlTests`), и все существующие проверки
    /// эффекта `configure(bindings:)` (REV-4, REV-15) сделаны на настоящем мониторе, читающем
    /// его `bindings` напрямую. `lastConfiguredBindings`/`configureCallCount` здесь раньше не
    /// читал ни один тест — мёртвая инфраструктура вводила в заблуждение так же, как мёртвый
    /// продакшн-код, и была удалена (WARN из ревью тестов); появится снова, если `DictationCoordinator`
    /// когда-нибудь получит собственный тест на переконфигурацию хоткея через этот мок.
    func configure(bindings: ShortcutBindings) {}
}

nonisolated final class MockAudioCapture: AudioCapture {
    private let log: CallLog
    var levelProvider: () -> Float = { 0 }
    var onMicrophoneLive: (() -> Void)?
    var onAudioFlowing: (() -> Void)?
    var onDeviceChange: ((DeviceChangeOutcome) -> Void)?
    var onUnusableInputFormat: ((AudioCaptureError) -> Void)?

    var samplesToReturn = [Float](repeating: 0.1, count: 16000)
    var errorToThrow: Error?

    /// Зеркалит `isCapturing` реального `MicrophoneCapture` — тестам входа REV-3 нужно
    /// имитировать «захват уже занят чужой сессией», не поднимая живой `AVCaptureSession`.
    var isCapturing = false

    /// Зеркалит одноимённый флаг реального захвата: экран пробы микрофона держит его за собой,
    /// пока открыт, и диктовка при этом не начинается.
    var isReservedByProbe = false

    /// Сессия, которую вернёт `start()` — конфигурируемая, чтобы тесты REV-2 (подмена
    /// устройства, AC4) и REV-3 (`cancel(session:)`) могли задавать `id`/`appliedDevice`/
    /// `deviceWasSubstituted`, не завися от живого захвата.
    var sessionToReturn = AudioSession(id: UUID(), startedAt: Date(), appliedDevice: nil, deviceWasSubstituted: false)
    private(set) var startCallCount = 0
    private(set) var cancelCallCount = 0
    private(set) var cancelledSessions: [AudioSession] = []

    init(log: CallLog) {
        self.log = log
    }

    func prepare() {}

    /// Буфер уже забрали. Настоящий `AudioThreadState.takeSamples()` очищает накопленное при
    /// первом чтении, и второй `stop()` возвращает пустоту — мок обязан повторять это, иначе
    /// тест на двойную остановку остался бы зелёным и на коде без защиты от повторного входа.
    private var samplesTaken = false

    func start() async throws -> AudioSession {
        log.record("capture.start")
        startCallCount += 1
        if let errorToThrow { throw errorToThrow }
        isCapturing = true
        samplesTaken = false
        return sessionToReturn
    }

    func stop() async -> [Float] {
        log.record("capture.stop")
        // Настоящий `stop()` ждёт слива буфера на своей очереди — это точка приостановки, в
        // которую успевает войти второй источник остановки (кнопка панели, пункт меню-бара).
        await Task.yield()
        isCapturing = false
        guard !samplesTaken else { return [] }
        samplesTaken = true
        return samplesToReturn
    }

    func cancel() {
        log.record("capture.cancel")
        cancelCallCount += 1
        isCapturing = false
    }

    func cancel(session: AudioSession) {
        log.record("capture.cancelSession")
        cancelCallCount += 1
        cancelledSessions.append(session)
        isCapturing = false
    }

    /// Оба вопроса про устройство (REV-34) мок отвечает пусто: конвейер диктовки их не
    /// задаёт, а составной `currentInputDevice()` собирается из них сам, в расширении протокола.
    func activeInputDevice() -> AudioInputDevice? { nil }

    func nextSessionInputDevice() -> AudioInputDevice? { nil }

    /// Список устройств, который отдаёт мок. Задаётся тестом — иначе прокси вокруг захвата
    /// нечем проверить: сравнение прокси с тем же вызовом всегда истинно (REV-40).
    var availableDevices: [AudioInputDevice] = []

    func availableInputDevices() -> [AudioInputDevice] { availableDevices }

    /// Последний применённый выбор. Нужен, чтобы отличить «выбор дошёл до захвата» от
    /// «выбор осел в настройках» — снаружи это неразличимо (REV-40).
    private(set) var selectedDeviceUID: String?

    func selectInputDevice(uid: String?) throws {
        selectedDeviceUID = uid
    }

    /// Пустой завершённый поток — конвейер диктовки его не читает, а протокол требует значение.
    var deviceListChanges: AsyncStream<[AudioInputDevice]> {
        AsyncStream { continuation in continuation.finish() }
    }
}

nonisolated final class MockASREngine: ASREngine, @unchecked Sendable {
    var isReady = true
    var transcriptToReturn = Transcript(text: "hello world")
    var errorToThrow: Error?
    private(set) var transcribeCallCount = 0
    private(set) var unloadCallCount = 0

    func prepare() async throws {}

    func unload() async {
        unloadCallCount += 1
        isReady = false
    }

    /// Зовётся, когда распознавание уже началось, — по этому сигналу тест гонки понимает,
    /// что первая остановка ушла в долгую часть конвейера и пора пускать вторую.
    var onTranscribeEntered: (() -> Void)?

    /// Одноразовая задержка внутри `transcribe`: держит первый вызов ровно там, где в жизни
    /// он проводит секунды, — на распознавании. Второй вызов проходит насквозь.
    var transcribeHold: (() async -> Void)?

    func transcribe(_ samples: [Float], language: ASRLanguage?) async throws -> Transcript {
        transcribeCallCount += 1
        let hold = transcribeHold
        transcribeHold = nil
        onTranscribeEntered?()
        await hold?()
        if let errorToThrow { throw errorToThrow }
        return transcriptToReturn
    }
}

nonisolated final class MockTextDelivery: TextDelivery {
    private let log: CallLog
    var outcomeToReturn: DeliveryOutcome = .pasted
    private(set) var deliveredText: String?

    init(log: CallLog) {
        self.log = log
    }

    func deliver(_ text: String, to target: NSRunningApplication?) async -> DeliveryOutcome {
        log.record("delivery.deliver")
        deliveredText = text
        return outcomeToReturn
    }
}

nonisolated final class MockTranscriptStore: TranscriptStoring {
    private let log: CallLog
    private(set) var appended: [TranscriptRecord] = []
    private(set) var outcomes: [(UUID, TranscriptDeliveryOutcome)] = []

    init(log: CallLog) {
        self.log = log
    }

    func append(_ record: TranscriptRecord) throws {
        log.record("history.append")
        appended.append(record)
    }

    func updateOutcome(id: UUID, outcome: TranscriptDeliveryOutcome, targetApplication: String?) throws {
        log.record("history.updateOutcome")
        outcomes.append((id, outcome))
    }
}

struct StubStorageFailure: Error {}

// Таблицы гейта записи (Task 12) — `PureGateCase`/`pureGateCases`/`GateCase`/`gateCases` —
// вынесены в `DictationCoordinatorGateTestSupport.swift`: этот файл уже стоял на пределе длины
// линтера до появления параметров шага перевода у `Rig`.

@MainActor
final class MockRecordingPanel: RecordingPanelPresenting {
    private(set) var log: [String] = []

    /// Фазы вызовов `show(phase:)` по порядку — сверяет переход `.connecting` → `.recording`.
    private(set) var shownPhases: [RecordingPanelPhase] = []

    /// Уведомления, показанные через `showNotice(_:)` (REV-2), по порядку.
    private(set) var notices: [String] = []

    func show(phase: RecordingPanelPhase) {
        log.append("show")
        shownPhases.append(phase)
    }

    func hide() { log.append("hide") }
    /// Показы для записи созвона считаются отдельно: панель одна, а конвейера два, и тест
    /// обязан видеть, чей показ произошёл.
    private(set) var callShows: [RecordingPanelPhase] = []

    func showCall(phase: RecordingPanelPhase, level: @escaping () -> Float) {
        callShows.append(phase)
        _ = level
    }

    private(set) var progress: [DictationFeedback] = []
    private(set) var profile: DictationProfileLabel?

    func setDictationProfile(_ profile: DictationProfileLabel?) { self.profile = profile }

    func showProcessing() {
        log.append("showProcessing")
        progress.append(.transcribing)
    }

    func updateDictation(_ feedback: DictationFeedback) { progress.append(feedback) }

    func finishDictation(pasted: Bool, rewrite: RewriteTrace?) {
        progress.append(.finished(pasted: pasted, rewrite: rewrite))
        hide()
    }

    func showNotice(_ text: String) {
        log.append("showNotice")
        notices.append(text)
    }
}
