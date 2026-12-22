//
//  DictationCoordinator.swift
//  Kekoso
//

import AppKit
import Foundation
import os

/// Запись истории — за протоколом, чтобы конвейер тестировался без файловой системы.
protocol TranscriptStoring {
    func append(_ record: TranscriptRecord) throws
    func updateOutcome(id: UUID, outcome: TranscriptDeliveryOutcome, targetApplication: String?) throws
}

extension TranscriptHistory: TranscriptStoring {}

/// Конвейер диктовки: хоткей → захват → движок → постобработка → история → вставка.
///
/// Порядок «история до вставки» здесь не деталь, а суть. История существует ровно для того
/// случая, когда вставка не удалась, — и если писать её после, то падение или отказ на
/// вставке уносит текст с собой, то есть страховка не срабатывает именно тогда, когда нужна.
/// Поэтому `history.append` завершается (вместе с `fsync`) до первого синтетического события.
///
/// Целевое приложение запоминается в момент **начала** записи, а не вставки: пока человек
/// говорит, фронтовое приложение может смениться — вспышкой уведомления, чужим окном,
/// переключением Spaces, — и вставка ушла бы не туда, где стоял курсор.
///
/// Токен сессии защищает от гонки «завершение пришло раньше, чем закончился асинхронный
/// старт»: очень быстрый тап даёт именно такую последовательность, и без токена устаревшее
/// завершение убивало бы уже начавшуюся следующую запись.
@MainActor
final class DictationCoordinator {
    let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "dictation")

    // Не `private`: `start()` живёт в `DictationCoordinator+Hotkey.swift` (REV-19) — тот же
    // приём, что `isSwappingEngine`/`translator` для расширений в других файлах.
    var hotkey: HotkeyMonitor
    private let capture: AudioCapture

    /// Движок распознавания — единственный сотрудник конвейера, который меняется при жизни
    /// координатора: пользователь выбирает другую модель в Models library (R10).
    /// Подменяется только парой `beginEngineSwap()` / `endEngineSwap(installing:)`
    /// (`DictationCoordinator+EngineSwap.swift`).
    var engine: ASREngine
    private let delivery: TextDelivery
    private let postProcessor: TextPostProcessing
    private let history: TranscriptStoring

    let panel: RecordingPanelPresenting
    private let appState: AppState

    /// Звук границ записи (R: раздел Sound Effects). Отдельная зависимость, а не вызов
    /// `NSSound` по месту: конвейер не должен знать ни про звуковую подсистему, ни про то,
    /// что звук может быть выключен, — как он не знает, чем именно ему покажут текст
    /// (`notify`).
    private let sounds: SoundEffectPlaying

    /// Язык, назначенный активной модели в Models library (`Auto` — `nil`).
    ///
    /// Замыканием, а не значением: человек меняет язык модели, пока приложение работает, и
    /// снимок, взятый при сборке координатора, устарел бы к первой же правке. Тот же приём, что
    /// у `installedModels` в `ActiveModelFileTranscriber`.
    ///
    /// У диктовки нет своего пикера языка — окно записи должно оставаться пустым, — поэтому
    /// настройка модели здесь и есть единственный источник подсказки.
    private let languageHint: @MainActor () -> ASRLanguage?

    /// Показ сообщения пользователю. Отдельным замыканием, а не прямым обращением к
    /// уведомлениям: конвейер не должен знать, чем именно ему покажут текст.
    private let notify: (String) -> Void

    // Зависимости шага перевода (R11) — читаются в `+Translation.swift`/`+Hotkey.swift`, поэтому
    // не `private` (как `isSwappingEngine`). `translator` — `nil` без ключа; `translationReadiness`
    // читается на старте сессии и различает «ключа нет» от «Keychain не читается» (REV-24);
    // `announce` — исход шага перевода, отдельно от `notify` (та — почему запись не началась).
    let translator: TextTranslating?
    let translationReadiness: @MainActor () -> TranslationReadiness
    let announce: (String) -> Void

    var makeRewriteSession: (ShortcutAction, String?) -> RewriteSession? = { _, _ in nil }
    var rewriteSession: RewriteSession?

    /// Настройки перевода, снятые в момент нажатия (R10, REV-61): начатая фраза доводится тем
    /// языком и моделью, с которыми началась, даже если их поменяли во время записи. Ключ снимком
    /// не является — `OpenRouterTranslator` читает его на каждый запрос. `nil` вне сессии.
    var sessionTranslationSettings: TranslationSettings?

    private var sessionToken = 0

    /// Сессия читается и `DictationCoordinator+EngineSwap.swift` (`beginEngineSwap()` не
    /// подменяет движок, пока запись идёт) — пишет её только основной файл, поэтому сеттер
    /// приватный, а не отсутствующий.
    private(set) var activeSession: Int?

    /// Действие, начавшее текущую сессию (R12): `.toggleRecording` для обычной диктовки,
    /// `.translateDictation` — когда результат нужно ещё и перевести. Живёт ровно на срок
    /// сессии — `beginRecording(action:)` заполняет его после `passesPreflightChecks()` (не
    /// раньше: отказ в преполётной проверке не должен оставлять действие сессии, которой не
    /// было), `finishSession()` сбрасывает.
    private(set) var sessionAction: ShortcutAction?

    /// Сессия, завершение которой уже начато.
    ///
    /// Пока запись останавливалась единственным способом — отпусканием хоткея, — повторный
    /// вход в `finishRecording()` был физически невозможен. Теперь остановить запись можно
    /// тремя путями: хоткеем, кнопкой `Stop` в панели и пунктом меню-бара, и они срабатывают
    /// одновременно на раз-два (двойной клик по кнопке; человек отпускает клавишу и на всякий
    /// случай жмёт `Stop`). Одного `guard let session = activeSession` для этого мало: между
    /// ним и первым `await capture.stop()` есть точка приостановки, в которую спокойно
    /// входит второй вызов с той же сессией — и дальше два вызова делят один буфер, который
    /// `AudioThreadState.takeSamples()` отдаёт ровно один раз. Тот, кому достаётся пустота,
    /// закрывает сессию с ложным «ничего не распознано», а настоящий обрывается на своей
    /// проверке `activeSession == session` — не дописав исход в историю.
    private var finishingSession: Int?

    /// Идёт смена движка (см. `beginEngineSwap()` в `DictationCoordinator+EngineSwap.swift`).
    /// Пока она идёт, запись не начинается: прежний движок уже выгружен, а новый ещё не готов.
    /// Читает и пишет только та расширенная реализация — здесь только чтение в
    /// `passesPreflightChecks()`, поэтому член не `private`, а просто `internal`.
    var isSwappingEngine = false
    private var targetApplication: NSRunningApplication?

    /// Перехватчик результата для экрана пробы в онбординге.
    ///
    /// Пока он установлен, распознанное уходит **в него**, а не в историю и не во вставку.
    /// Проба на экране онбординга — это проверка распознавания, а не проверка вставки:
    /// вставлять посреди онбординга в неизвестно какое чужое окно значило бы ставить
    /// эксперимент на данных пользователя. Тестовая фраза по той же причине не попадает
    /// в историю — это не продиктованный текст, а проверка связи.
    var trialSink: ((Result<String, ShortcutTrialFailure>) -> Void)?

    init(
        hotkey: HotkeyMonitor,
        capture: AudioCapture,
        engine: ASREngine,
        delivery: TextDelivery,
        postProcessor: TextPostProcessing = TextPostProcessor(),
        history: TranscriptStoring,
        panel: RecordingPanelPresenting,
        appState: AppState,
        sounds: SoundEffectPlaying = SilentSoundEffectPlayer(),
        languageHint: @escaping @MainActor () -> ASRLanguage? = { nil },
        notify: @escaping (String) -> Void = { _ in },
        translator: TextTranslating? = nil,
        translationReadiness: @escaping @MainActor () -> TranslationReadiness = { .notConfigured },
        announce: @escaping (String) -> Void = { _ in }
    ) {
        self.hotkey = hotkey
        self.capture = capture
        self.engine = engine
        self.delivery = delivery
        self.postProcessor = postProcessor
        self.history = history
        self.panel = panel
        self.appState = appState
        self.sounds = sounds
        self.languageHint = languageHint
        self.notify = notify
        self.translator = translator
        self.translationReadiness = translationReadiness
        self.announce = announce
    }

    // `start()`/`admitRecording` — в `DictationCoordinator+Hotkey.swift`: подписка на хоткей и
    // допуск к записи (REV-19/36) вынесены отдельным файлом, как `+EngineSwap` и `+Translation`.

    // MARK: - Запись

    /// Начинает запись, если `admitRecording(action:)` (`+Hotkey.swift`, REV-36) пропускает —
    /// путь панели/меню-бара/`AppEnvironment+Recording`; хоткей идёт теми же двумя шагами сам
    /// (`start()`): ему нужно занять сессию синхронно, в кадре ответа монитору.
    /// `action` — чем начата сессия (R12); умолчание `.toggleRecording` — ради существующих вызовов.
    func beginRecording(action: ShortcutAction = .toggleRecording) async {
        guard admitRecording(action: action) else { return }
        let session = openSession(action: action)
        await startCapture(session: session)
    }

    /// Занимает сессию и показывает, что микрофон открывается, — синхронно, без точек
    /// приостановки (REV-56), сразу за принятым `admitRecording(action:)` в том же кадре стека:
    /// до запуска `Task` главный поток успевает выполнить другой синхронный код —
    /// `beginEngineSwap()` по клику «Make active», — и с незанятой сессией тот выгрузил бы
    /// движок под уже принятую запись. С занятой — отказывает сам; откатывать автомат сочетаний
    /// из async-кода не приходится: отказ старта всегда синхронный и покрыт монитором (REV-19).
    func openSession(action: ShortcutAction) -> Int {
        sessionToken += 1
        let session = sessionToken
        activeSession = session
        sessionAction = action

        // Целевое приложение фиксируется здесь, а не при вставке.
        targetApplication = NSWorkspace.shared.frontmostApplication
        rewriteSession = action == .translateDictation || trialSink != nil
            ? nil : makeRewriteSession(action, targetApplication?.bundleIdentifier)

        appState.recordingState = .recording
        // Звук — до панели: человек, диктующий не глядя на экран (панель может быть выключена
        // вовсе, вид `none`), узнаёт об открытом микрофоне только по нему.
        sounds.play(.start)
        panel.setDictationProfile(action == .translateDictation || trialSink != nil
            ? nil : DictationProfileLabel(mode: rewriteSession?.mode))
        panel.show(phase: .connecting)

        // Первый буфер — граница между «подключаюсь» и «идёт запись» (R14): на Bluetooth
        // подъём SCO-линка занимает 2–3.5 с, и мгновенный `.recording` соврал бы человеку,
        // что запись уже началась. Колбэк переустанавливается на каждую сессию, а не один
        // раз в `start()`: экран пробы в онбординге (`MicrophoneStepView`) обнуляет
        // `onAudioFlowing` на своём `onDisappear`, и без переустановки здесь конвейер
        // остался бы без хука после первого визита на онбординг.
        capture.onAudioFlowing = { [weak self] in
            Task { @MainActor [weak self] in self?.handleFirstBufferArrived(session: session) }
        }
        return session
    }

    /// Открывает захват для занятой сессии — единственная часть старта с точкой приостановки.
    func startCapture(session: Int) async {
        do {
            let audioSession = try await capture.start()
            guard activeSession == session else { return }
            // REV-2 (AC4): подмена устройства — не ошибка и не повод прерывать запись, но
            // молчать о ней нельзя. Панель уже на экране в момент старта (`.connecting` выше),
            // поэтому уведомление едет туда же, а не в отдельный канал.
            if audioSession.deviceWasSubstituted {
                let appliedName = audioSession.appliedDevice?.name
                panel.showNotice(DictationLogic.deviceSubstitutionNotice(appliedDeviceName: appliedName))
            }
        } catch {
            logger.error("failed to start capture: \(String(describing: error), privacy: .public)")
            guard activeSession == session else { return }
            finishWithoutText(
                message: Localized.text("Kekoso could not start recording from your microphone."),
                trialFailure: .microphoneUnavailable
            )
        }
    }

    /// Предполётные проверки записи, вынесенные из `beginRecording()` отдельным методом —
    /// Возвращает `false`, если начинать запись нельзя — причина уже объяснена человеку
    /// (уведомление) или залогирована.
    ///
    /// Не `private`: с REV-36 вызывается также из `admitRecording(action:)` в
    /// `DictationCoordinator+Hotkey.swift` — тем же приёмом, что `panel`/`isSwappingEngine`
    /// в этом файле.
    func passesPreflightChecks() -> Bool {
        // Смена модели в процессе: прежний движок уже выгружен, новый ещё поднимается —
        // начать запись сейчас значило бы записать речь и потерять её на распознавании.
        guard !isSwappingEngine else {
            logger.info("shortcut ignored: a model switch is in progress")
            notify(Localized.text("Kekoso is switching models — try again in a moment."))
            return false
        }

        // Движок не готов (не поднялся или был выгружен неудачной сменой модели) — отказ ДО
        // записи, иначе слова человека доходят до распознавания и теряются там.
        guard engine.isReady else {
            logger.info("shortcut ignored: the speech model is not ready")
            notify(Localized.text("No speech model is ready. Pick one in Models library."))
            return false
        }

        // Экран проверки микрофона держит захват за собой (REV-3, REV-19, REV-20): резерв
        // привязан к активности окна экрана, а не к его существованию (REV-22).
        guard !capture.isReservedByProbe else {
            logger.info("shortcut ignored: the microphone check screen owns the capture")
            return false
        }
        return true
    }

    /// Завершает запись и проводит текст через весь конвейер.
    ///
    /// Повторный вызов для той же сессии — не ошибка, а норма (см. `finishingSession`): три
    /// источника остановки живут независимо друг от друга, и второй из них обязан выйти
    /// молча, а не начать второе завершение той же записи.
    func finishRecording() async {
        guard let session = activeSession, finishingSession != session else { return }
        finishingSession = session

        appState.recordingState = .processing
        sounds.play(.stop)
        panel.showProcessing()

        let samples = await capture.stop()
        guard activeSession == session else { return }

        guard !DictationLogic.isTooShort(sampleCount: samples.count) else {
            // Короткое нажатие до движка не доходит: он ответил бы `invalidAudioData`,
            // а это системная ошибка про формат данных, а не подсказка человеку.
            finishWithoutText(message: DictationLogic.tooShortMessage, trialFailure: .tooShort)
            return
        }

        let text: String
        do {
            let transcript = try await engine.transcribe(samples, language: languageHint())
            text = postProcessor.process(transcript.text)
        } catch {
            logger.error("transcription failed: \(String(describing: error), privacy: .public)")
            guard activeSession == session else { return }
            finishWithoutText(
                message: Localized.text("Kekoso could not transcribe that recording."),
                trialFailure: .engineNotReady
            )
            return
        }

        guard activeSession == session else { return }
        guard !text.isEmpty else {
            finishWithoutText(
                message: Localized.text("Nothing was recognised in that recording."),
                trialFailure: .silence
            )
            return
        }

        if let trialSink {
            finishSession()
            trialSink(.success(text))
            return
        }

        await processAndDeliver(text, session: session, duration: DictationLogic.duration(sampleCount: samples.count))
    }

    /// Отменяет запись: ничего не распознаётся, ничего не пишется в историю, ничего
    /// не вставляется.
    func cancelRecording() {
        guard activeSession != nil else { return }
        capture.cancel()
        finishSession()
    }

    // MARK: - Доставка

    func deliver(_ pending: TranscriptRecord, session: Int) async {
        let target = targetApplication
        var record = pending
        record.targetApplication = target?.localizedName
        do {
            try history.append(record)
        } catch {
            logger.error("failed to write history: \(String(describing: error), privacy: .public)")
        }

        if sessionAction != .translateDictation { panel.updateDictation(.pasting) }
        let outcome = await delivery.deliver(record.text, to: target)
        guard activeSession == session else { return }

        do {
            try history.updateOutcome(
                id: record.id,
                outcome: DictationLogic.historyOutcome(from: outcome),
                targetApplication: target?.localizedName
            )
        } catch {
            logger.error("failed to update history outcome: \(String(describing: error), privacy: .public)")
        }

        if case .notDelivered(let reason) = outcome {
            notify(DictationLogic.failureMessage(for: reason))
        }

        finishSession(pasted: sessionAction == .translateDictation ? nil : outcome == .pasted, rewrite: record.rewrite)
        NotificationCenter.default.post(name: .dictationHistoryChanged, object: nil)
    }

    // MARK: - Вспомогательное

    /// Переводит панель из «подключаюсь…» в запись по приходу первого буфера, не важно какого
    /// содержимого (`onAudioFlowing`, а не `onMicrophoneLive`). Сверка с `activeSession` ловит
    /// колбэк, пришедший после отмены или завершения — иначе скрытая панель воскресла бы.
    private func handleFirstBufferArrived(session: Int) {
        guard activeSession == session, finishingSession != session else { return }
        panel.show(phase: .recording)
    }

    /// Завершает сессию без текста: сообщает причину и возвращает всё в исходное состояние —
    /// записи в истории при этом не появляется. На экране пробы причина уходит в `trialSink`
    /// вместо уведомления: History в картине мира человека там ещё не существует.
    private func finishWithoutText(message: String, trialFailure: ShortcutTrialFailure) {
        finishSession()
        if let trialSink {
            trialSink(.failure(trialFailure))
        } else {
            notify(message)
        }
    }

    /// Возвращает конвейер в исходное состояние и убирает панель.
    private func finishSession(pasted: Bool? = nil, rewrite: RewriteTrace? = nil) {
        activeSession = nil
        rewriteSession?.cancel()
        rewriteSession = nil
        sessionAction = nil
        sessionTranslationSettings = nil
        finishingSession = nil
        targetApplication = nil
        if let pasted {
            panel.finishDictation(pasted: pasted, rewrite: rewrite)
        } else {
            panel.hide()
        }
        appState.recordingState = .idle
    }
}
