//
//  DictationCoordinatorTests.swift
//  KekosoTests
//

import AppKit
import Foundation
import Testing
@testable import Kekoso

/// Тесты конвейера диктовки на подменённых подсистемах. Здесь сходятся все слои, и здесь же
/// теряются слова пользователя, поэтому проверяется не только результат, но и **порядок**:
/// запись в историю обязана завершиться до первой попытки вставки, иначе страховка не
/// срабатывает ровно в том случае, ради которого заведена.
/// Живой микрофон, движок и вставка в чужое приложение проверяются вручную
/// (plan.md, задача 21, пункт Manual).
/// Стенд (`Rig`) и подменённые подсистемы — в `DictationCoordinatorTestSupport.swift`.
@MainActor
@Suite("Конвейер диктовки (DictationCoordinator / DictationLogic)")
struct DictationCoordinatorTests {
    // MARK: - Пороги и тексты

    @Test("реплика короче 0.3 секунды до движка не доходит")
    func shortPressIsRejectedByThreshold() {
        let rate = AudioCaptureLogic.targetSampleRate

        #expect(DictationLogic.isTooShort(sampleCount: Int(rate * 0.2)))
        #expect(!DictationLogic.isTooShort(sampleCount: Int(rate * 0.5)))
        #expect(DictationLogic.isTooShort(sampleCount: 0))
    }

    @Test("нулевая частота дискретизации не приводит к делению на ноль")
    func zeroSampleRateIsHandled() {
        #expect(DictationLogic.isTooShort(sampleCount: 16000, sampleRate: 0))
    }

    @Test("каждое сообщение о неудачной вставке говорит, где искать текст")
    func everyFailureMessagePointsToHistory() {
        let failures: [DeliveryFailure] = [
            .noFocusedTextField,
            .postEventAccessDenied,
            .pasteNotAcknowledged,
            .secureInputActive(blamedProcess: "loginwindow")
        ]

        for failure in failures {
            #expect(DictationLogic.failureMessage(for: failure).contains("History"))
        }
    }

    @Test("исход доставки переносится в историю")
    func deliveryOutcomeMapsToHistoryOutcome() {
        #expect(DictationLogic.historyOutcome(from: .pasted) == .delivered)

        let failed = DictationLogic.historyOutcome(from: .notDelivered(reason: .noFocusedTextField))
        guard case .notDelivered(let reason) = failed else {
            Issue.record("исход обязан быть notDelivered")
            return
        }
        #expect(reason.contains("History"))
    }

    // MARK: - Полный путь

    @Test("история пишется ДО вставки — иначе отказ на вставке уносит текст с собой")
    func historyIsWrittenBeforeDelivery() async {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "  привет   мир ")

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        let log = rig.log.entries
        guard let appendIndex = log.firstIndex(of: "history.append"),
              let deliverIndex = log.firstIndex(of: "delivery.deliver") else {
            Issue.record("в журнале нет обоих вызовов: \(log)")
            return
        }
        #expect(appendIndex < deliverIndex)
    }

    @Test("границы записи озвучены: старт при открытии микрофона, остановка при закрытии")
    func recordingBoundariesAreAnnouncedBySound() async {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "привет")

        await rig.coordinator.beginRecording()
        #expect(rig.sounds.cues == [.start])

        await rig.coordinator.finishRecording()
        #expect(rig.sounds.cues == [.start, .stop])
    }

    @Test("отказ до начала записи не звучит: звук обещает открытый микрофон")
    func rejectedRecordingIsSilent() async {
        let rig = Rig()
        rig.engine.isReady = false

        await rig.coordinator.beginRecording()

        #expect(rig.sounds.cues.isEmpty)
    }

    @Test("текст проходит постобработку до истории и до вставки")
    func textIsPostProcessedOnce() async {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "  привет   мир ")

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.history.appended.first?.text == "привет мир")
        #expect(rig.delivery.deliveredText == "привет мир")
    }

    @Test("успешная вставка отмечается в истории как доставленная")
    func successfulDeliveryIsRecorded() async {
        let rig = Rig()

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.history.outcomes.first?.1 == .delivered)
        #expect(rig.notifications.isEmpty, "при удачной вставке пользователя не дёргают")
    }

    @Test("состояние проходит через запись и обработку и возвращается в простой")
    func stateGoesThroughRecordingAndProcessing() async {
        let rig = Rig()

        #expect(rig.appState.recordingState == .idle)
        await rig.coordinator.beginRecording()
        #expect(rig.appState.recordingState == .recording)

        await rig.coordinator.finishRecording()
        #expect(rig.appState.recordingState == .idle)
        #expect(rig.panel.log.contains("showProcessing"))
        #expect(rig.panel.log.last == "hide")
    }

    // MARK: - Взаимное исключение с экраном проверки микрофона (REV-3, REV-19, REV-20)
    //
    // Захват один на приложение: одна активная сессия и один комплект колбэков. Экран пробы
    // микрофона в онбординге («Run setup again» открывает его поверх работающего конвейера)
    // держит захват за собой, пока открыт, — и диктовка в это время не начинается. Без этого
    // её `start()` получал от чужой сессии `alreadyStarting` и объявлял человеку, что микрофон
    // недоступен, при полностью свободном микрофоне.

    @Test("хоткей поверх открытого экрана проверки микрофона не начинает запись")
    func shortcutIsIgnoredWhileProbeOwnsCapture() async {
        let rig = Rig()
        rig.capture.isReservedByProbe = true

        await rig.coordinator.beginRecording()

        #expect(rig.capture.startCallCount == 0, "к занятому пробой захвату второй потребитель не идёт")
        #expect(rig.appState.recordingState == .idle)
        #expect(rig.panel.shownPhases.isEmpty, "панель записи не должна появляться")
        #expect(rig.notifications.isEmpty, "обычный порядок вещей не объявляется человеку поломкой")
    }

    @Test("после закрытия экрана проверки микрофона запись по хоткею снова начинается")
    func shortcutWorksAfterProbeReleasesCapture() async {
        let rig = Rig()
        rig.capture.isReservedByProbe = true
        await rig.coordinator.beginRecording()

        rig.capture.isReservedByProbe = false
        await rig.coordinator.beginRecording()

        #expect(rig.capture.startCallCount == 1, "резерв снят — запись начинается обычным образом")
        #expect(rig.appState.recordingState == .recording)
    }

    // MARK: - Фаза «подключаюсь…» (R14, AC15, AC16)

    @Test("первый буфер переводит панель из .connecting в .recording")
    func firstBufferSwitchesPanelToRecording() async {
        let rig = Rig()

        await rig.coordinator.beginRecording()
        #expect(rig.panel.shownPhases == [.connecting])

        rig.capture.onAudioFlowing?()
        await Task.yield() // колбэк хопает на MainActor, как и с реального аудиопотока
        #expect(rig.panel.shownPhases == [.connecting, .recording])
    }

    @Test("отмена и запоздавший буфер во время подключения не оставляют панель висеть")
    func cancelAndLateBufferDuringConnectingDoNotStickPanel() async {
        let rig = Rig()

        await rig.coordinator.beginRecording()
        rig.coordinator.cancelRecording()
        rig.capture.onAudioFlowing?() // запоздавший буфер не должен воскресить панель
        await Task.yield()

        #expect(rig.panel.shownPhases == [.connecting])
        #expect(rig.panel.log.last == "hide")
        #expect(rig.appState.recordingState == .idle)
    }

    @Test("завершение до прихода первого буфера не оставляет панель висеть")
    func finishDuringConnectingHidesPanel() async {
        let rig = Rig()

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.panel.shownPhases == [.connecting])
        #expect(rig.panel.log.last == "hide")
        #expect(rig.appState.recordingState == .idle)
    }

    @Test("длительность реплики считается по числу сэмплов, а не по времени с нажатия")
    func durationComesFromSampleCountNotWallClock() async {
        let rig = Rig()
        // Пачка сэмплов уже не включает подъём SCO-линка на Bluetooth — 0.5 с речи не
        // должны попасть под порог «слишком коротко», сколько бы ни прошло с нажатия.
        let rate = AudioCaptureLogic.targetSampleRate
        rig.capture.samplesToReturn = [Float](repeating: 0.1, count: Int(rate * 0.5))

        await rig.coordinator.beginRecording()
        rig.capture.onAudioFlowing?()
        await Task.yield()
        await rig.coordinator.finishRecording()

        #expect(rig.engine.transcribeCallCount == 1)
        #expect(rig.history.appended.first?.duration != nil)
    }

    // MARK: - Подмена устройства при старте (REV-2, AC4)

    @Test("подмена устройства при старте показывает ненавязчивое уведомление на панели, а не ошибку")
    func deviceSubstitutionAtStartShowsPanelNotice() async {
        let rig = Rig()
        let appliedDevice = AudioInputDevice(
            id: 51,
            uid: "BuiltInMicrophoneDevice",
            name: "MacBook Pro Microphone",
            isDefault: true
        )
        rig.capture.sessionToReturn = AudioSession(
            id: UUID(),
            startedAt: Date(),
            appliedDevice: appliedDevice,
            deviceWasSubstituted: true
        )

        await rig.coordinator.beginRecording()

        #expect(rig.panel.notices == [
            DictationLogic.deviceSubstitutionNotice(appliedDeviceName: "MacBook Pro Microphone")
        ])
        #expect(rig.notifications.isEmpty, "подмена — не ошибка, отдельного уведомления быть не должно")
        #expect(rig.appState.recordingState == .recording, "запись не прерывается подменой")
    }

    @Test("обычный старт без подмены устройства не показывает уведомление на панели")
    func startWithoutSubstitutionShowsNoPanelNotice() async {
        let rig = Rig()
        // `sessionToReturn` по умолчанию несёт `deviceWasSubstituted: false`.

        await rig.coordinator.beginRecording()

        #expect(rig.panel.notices.isEmpty)
    }

    // MARK: - Три источника остановки (REV-1)

    /// Запись останавливают три независимых пути — хоткей, кнопка `Stop` в панели и пункт
    /// меню-бара. Они срабатывают одновременно легко: двойной клик по кнопке или «отпустил
    /// клавишу и на всякий случай нажал Stop». Без защиты от повторного входа два вызова
    /// делят один буфер, который отдаётся ровно один раз, и человек видит ложное «ничего не
    /// распознано» поверх текста, который на самом деле вставился.
    @Test("двойная остановка одной записи проводит её по конвейеру ровно один раз")
    func stoppingTwiceRunsThePipelineOnce() async {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "привет мир")

        // Момент гонки ловится точно: первая остановка уже забрала буфер и ушла в
        // распознавание — самую долгую часть конвейера, — и ровно тогда приходит вторая, как
        // приходит клик по кнопке `Stop` вслед за отпущенным хоткеем. Буфер к этому моменту
        // уже забран, и второй вызов получает пустоту.
        let gate = StopGate()
        let entered = Box(false)
        rig.engine.onTranscribeEntered = { entered.value = true }
        rig.engine.transcribeHold = { await gate.wait() }

        await rig.coordinator.beginRecording()
        async let first: Void = rig.coordinator.finishRecording()
        while !entered.value {
            await Task.yield()
        }
        await rig.coordinator.finishRecording()
        await gate.release()
        await first

        let deliveries = rig.log.entries.filter { $0 == "delivery.deliver" }
        let appends = rig.log.entries.filter { $0 == "history.append" }

        #expect(deliveries.count == 1, "журнал: \(rig.log.entries)")
        #expect(appends.count == 1)
        #expect(rig.delivery.deliveredText == "привет мир", "продиктованный текст не должен пропасть")
        #expect(rig.notifications.isEmpty, "второй вызов не должен объявлять о неудаче: \(rig.notifications)")
        #expect(rig.log.entries.contains("history.updateOutcome"), "исход записи обязан дойти до истории")
    }

    /// Обратная сторона: защита действует ровно на одну сессию и не должна пережить её —
    /// иначе следующая запись не остановилась бы вовсе.
    @Test("следующая запись после двойной остановки завершается нормально")
    func theNextRecordingStillFinishes() async {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "первый")

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()
        await rig.coordinator.finishRecording()

        rig.engine.transcriptToReturn = Transcript(text: "второй")
        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.log.entries.filter { $0 == "delivery.deliver" }.count == 2)
        #expect(rig.delivery.deliveredText == "второй")
    }

    // MARK: - Действие сессии (R12)

    /// Хоткей — единственный канал, из которого координатор узнаёт, чем именно начата сессия:
    /// если это перестанет доезжать до `sessionAction`, перевод результата в
    /// `translateDictation` станет неотличим от обычной диктовки уже на этом шаге, до всякой
    /// постобработки.
    @Test("действие, которым начат хоткей, доезжает до координатора и снимается после сессии")
    func hotkeyActionReachesCoordinatorAndClearsAfterSession() async throws {
        // `.translateDictation` с Task 15 отклоняется на входе без настроенного переводчика
        // (`admitRecording`, AC1) — этому тесту нужен не сам перевод, а факт
        // доставки действия до `sessionAction`, поэтому переводчик здесь сконфигурирован.
        let settings = TranslationSettings(
            sourceLanguage: nil, targetLanguage: ASRLanguage(code: "en"), model: "openrouter/free", prompt: nil
        )
        let rig = Rig(translator: MockTranslator(log: CallLog()), translationReadiness: { .ready(settings) })
        rig.engine.transcriptToReturn = Transcript(text: "привет")
        try rig.coordinator.start()

        rig.hotkey.pressStart(.translateDictation)
        for _ in 0..<200 where rig.coordinator.sessionAction == nil {
            await Task.yield()
        }

        #expect(rig.coordinator.sessionAction == .translateDictation)

        await rig.coordinator.finishRecording()
        #expect(rig.coordinator.sessionAction == nil, "действие обязано сняться вместе с сессией")
    }

    /// Действие по умолчанию — обычная диктовка: панель, меню-бар и остальные вызывающие
    /// `beginRecording()` без параметра не должны получить перевод там, где его не просили.
    @Test("хоткей без перевода оставляет действие сессии toggleRecording")
    func hotkeyToggleActionIsRecordedAsToggleRecording() async throws {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "привет")
        try rig.coordinator.start()

        rig.hotkey.pressStart(.toggleRecording)
        for _ in 0..<200 where rig.coordinator.sessionAction == nil {
            await Task.yield()
        }

        #expect(rig.coordinator.sessionAction == .toggleRecording)
    }

    // MARK: - REV-19: отказ старта во время активной сессии

    /// Синхронный ответ `onPressStart` — единственный канал, которым монитор узнаёт, что старт
    /// не принят (REV-19): без него нажатие во время идущей записи/перевода не просто
    /// игнорировалось бы координатором, оно оставляло бы автомат `ShortcutStateMachine` в
    /// уверенности, что запись идёт, и следующее (настоящее) нажатие терялось бы.
    @Test("повторный старт во время идущей записи отклоняется синхронно и молча (R17)")
    func hotkeyStartIsRejectedWhileSessionIsActive() async throws {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "привет")
        try rig.coordinator.start()

        let firstAccepted = rig.hotkey.pressStart(.toggleRecording)
        #expect(firstAccepted, "первый старт при пустом activeSession обязан быть принят")
        // REV-56: сессия занята в том же кадре, что и ответ монитору, — без ожидания `Task`.
        #expect(rig.coordinator.activeSession != nil)

        let secondAccepted = rig.hotkey.pressStart(.toggleRecording)
        #expect(!secondAccepted, "второй старт во время идущей записи обязан быть отклонён")
        // REV-60: по R17 повторное нажатие в это время игнорируется, как во время
        // распознавания, — без системного уведомления поверх чужого приложения.
        #expect(rig.announcements.isEmpty)
        #expect(rig.notifications.isEmpty)

        await rig.coordinator.finishRecording()
    }
}

/// Синхронный допуск к записи через хоткей (REV-36) — до этой правки `onPressStart` проверял
/// только `activeSession == nil`, а гейт перевода срабатывал позже, внутри async
/// `beginRecording()`: монитор получал `true`, автомат считал, что запись пошла, а координатор
/// её не начинал вовсе — следующее (настоящее) нажатие терялось. Отдельный `@Suite`, а не
/// продолжение `DictationCoordinatorTests` — тот уже стоял у лимита `type_body_length`.
@MainActor
@Suite("Хоткей: синхронный допуск к записи (REV-36)")
struct DictationCoordinatorHotkeyAdmissionTests {
    @Test("хоткей .translateDictation без переводчика отклоняется синхронно и объявляет причину")
    func hotkeyTranslateDictationWithoutTranslatorIsRejectedSynchronously() throws {
        let rig = Rig() // ни `translator`, ни `translationReadiness` не заданы
        rig.engine.transcriptToReturn = Transcript(text: "привет")
        try rig.coordinator.start()

        let accepted = rig.hotkey.pressStart(.translateDictation)

        #expect(!accepted, "onPressStart обязан отклонить старт синхронно, не дожидаясь beginRecording")
        #expect(rig.coordinator.activeSession == nil, "автомат не должен считать, что запись идёт")
        #expect(rig.announcements == [TranslationLogic.notConfiguredMessage])
        #expect(rig.capture.startCallCount == 0)
    }

    @Test("хоткей отклоняется синхронно, если движок не готов")
    func hotkeyStartIsRejectedWhenEngineIsNotReady() throws {
        let rig = Rig()
        rig.engine.isReady = false
        try rig.coordinator.start()

        let accepted = rig.hotkey.pressStart(.toggleRecording)

        #expect(!accepted, "движок не готов — синхронный ответ обязан быть отказом, а не молчаливым `true`")
        #expect(rig.coordinator.activeSession == nil)
    }

    @Test("обычный хоткей принимается синхронно, и запись действительно начинается")
    func hotkeyStartIsAcceptedAndRecordingProceeds() async throws {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "привет")
        try rig.coordinator.start()

        let accepted = rig.hotkey.pressStart(.toggleRecording)
        #expect(accepted)

        for _ in 0..<200 where rig.coordinator.activeSession == nil {
            await Task.yield()
        }

        #expect(rig.coordinator.activeSession != nil)
        #expect(rig.appState.recordingState == .recording)

        await rig.coordinator.finishRecording()
    }
}

/// Управляемая задержка для теста гонки: держит первый `stop()` внутри, пока тест не отпустит.
actor StopGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isReleased = false

    func wait() async {
        guard !isReleased else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        isReleased = true
        continuation?.resume()
        continuation = nil
    }
}
