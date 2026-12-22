//
//  DictationCoordinatorFailureTests.swift
//  KekosoTests
//

import AppKit
import Foundation
import Testing
@testable import Kekoso

/// Вторая половина тестов конвейера диктовки: что происходит, когда всё идёт не по-хорошему —
/// неудачная вставка, пустая расшифровка, отмена и смена движка
/// посреди работы. Отделена от `DictationCoordinatorTests` (счастливый путь и фазы записи)
/// по теме, а не по размеру: стенд у обоих сьютов общий —
/// `DictationCoordinatorTestSupport.swift`.
@MainActor
@Suite("Конвейер диктовки: отказы, отмена и смена движка")
struct DictationCoordinatorFailureTests {
    // MARK: - Неудачные исходы

    @Test("неудачная вставка уведомляет пользователя, а текст остаётся в истории")
    func failedDeliveryNotifiesAndKeepsText() async {
        let rig = Rig()
        rig.delivery.outcomeToReturn = .notDelivered(reason: .pasteNotAcknowledged)

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.history.appended.count == 1)
        #expect(rig.notifications.count == 1)
        #expect(rig.notifications.first?.contains("History") == true)

        guard case .notDelivered = rig.history.outcomes.first?.1 else {
            Issue.record("исход в истории обязан быть notDelivered")
            return
        }
    }

    @Test("без активного поля ввода текст попадает только в историю, и пользователь уведомлён")
    func noFocusedFieldStillKeepsTheText() async {
        let rig = Rig()
        rig.delivery.outcomeToReturn = .notDelivered(reason: .noFocusedTextField)

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.history.appended.count == 1)
        #expect(rig.notifications.first?.contains("no text field") == true)
    }

    @Test("короткое нажатие не доходит до движка и не создаёт записи в истории")
    func shortPressNeverReachesTheEngine() async {
        let rig = Rig()
        rig.capture.samplesToReturn = [Float](repeating: 0.1, count: 1000)

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.engine.transcribeCallCount == 0)
        #expect(rig.history.appended.isEmpty)
        #expect(rig.notifications.first == DictationLogic.tooShortMessage)
        #expect(rig.appState.recordingState == .idle)
    }

    @Test("ошибка распознавания не создаёт записи в истории и не молчит")
    func transcriptionFailureIsReported() async {
        let rig = Rig()
        rig.engine.errorToThrow = ASREngineError.transcriptionFailed("stub")

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.history.appended.isEmpty)
        #expect(rig.delivery.deliveredText == nil)
        #expect(rig.notifications.count == 1)
    }

    @Test("пустая расшифровка не пишется в историю и не вставляется")
    func emptyTranscriptIsNotDelivered() async {
        let rig = Rig()
        rig.engine.transcriptToReturn = Transcript(text: "   ")

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.history.appended.isEmpty)
        #expect(rig.delivery.deliveredText == nil)
        #expect(rig.notifications.count == 1)
    }

    // MARK: - Отмена

    @Test("отмена по Esc не создаёт записи в истории и ничего не вставляет")
    func cancelLeavesNoTrace() async {
        let rig = Rig()

        await rig.coordinator.beginRecording()
        rig.coordinator.cancelRecording()

        #expect(rig.capture.cancelCallCount == 1)
        #expect(rig.history.appended.isEmpty)
        #expect(rig.delivery.deliveredText == nil)
        #expect(rig.appState.recordingState == .idle)
        #expect(rig.panel.log.last == "hide")
    }

    @Test("после отмены запоздавшее завершение не запускает распознавание")
    func lateFinishAfterCancelIsIgnored() async {
        let rig = Rig()

        await rig.coordinator.beginRecording()
        rig.coordinator.cancelRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.engine.transcribeCallCount == 0)
        #expect(rig.history.appended.isEmpty)
    }

    @Test("повторное нажатие при уже идущей записи не открывает вторую сессию")
    func secondBeginIsIgnoredWhileRecording() async {
        let rig = Rig()

        await rig.coordinator.beginRecording()
        await rig.coordinator.beginRecording()

        #expect(rig.capture.startCallCount == 1)
    }

    // MARK: - Постобработка

    @Test("постобработка схлопывает пробелы и снимает ведущий пробел движка")
    func postProcessorNormalisesWhitespace() {
        let processor = TextPostProcessor()

        #expect(processor.process(" привет   мир \n") == "привет мир")
        #expect(processor.process("   ") == "")
        #expect(processor.process("hello") == "hello")
    }

    // MARK: - Подмена движка (смена активной модели, R10)

    /// Смена модели меняет одного сотрудника конвейера, а не пересобирает его: хоткей,
    /// захват, панель и история к выбору модели отношения не имеют.
    @Test("смена движка вне записи проходит, и распознаёт уже новый движок")
    @MainActor
    func engineSwapInstallsTheNewCollaborator() async {
        let rig = Rig()
        let replacement = MockASREngine()
        replacement.transcriptToReturn = Transcript(text: "новая модель")

        #expect(rig.coordinator.beginEngineSwap() == true)
        rig.coordinator.endEngineSwap(installing: replacement)

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(replacement.transcribeCallCount == 1)
        #expect(rig.engine.transcribeCallCount == 0)
        #expect(rig.delivery.deliveredText == "новая модель")
    }

    // MARK: - Резерв на время смены модели

    /// Дефект, который это закрывает: `switchModel(to:)` проверяет «идёт ли запись» один раз,
    /// а дальше стоят две точки приостановки — выгрузка прежнего движка и `prepare()` нового
    /// (секунды компиляции CoreML). В этот зазор человек успевает нажать хоткей, и запись
    /// пошла бы на **уже выгруженном** движке: речь записана, а на распознавании потеряна.
    @Test("пока идёт смена модели, хоткей не начинает запись, а объясняет отказ")
    @MainActor
    func recordingIsRefusedWhileTheEngineIsBeingSwapped() async {
        let rig = Rig()

        #expect(rig.coordinator.beginEngineSwap() == true)
        await rig.coordinator.beginRecording()

        #expect(rig.engine.transcribeCallCount == 0)
        #expect(rig.capture.startCallCount == 0)
        #expect(rig.notifications.isEmpty == false)
    }

    @Test("после завершения смены хоткей снова работает — уже новым движком")
    @MainActor
    func recordingResumesAfterTheSwapEnds() async {
        let rig = Rig()
        let replacement = MockASREngine()
        replacement.transcriptToReturn = Transcript(text: "после смены")

        #expect(rig.coordinator.beginEngineSwap() == true)
        rig.coordinator.endEngineSwap(installing: replacement)

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(replacement.transcribeCallCount == 1)
        #expect(rig.delivery.deliveredText == "после смены")
    }

    @Test("смену модели нельзя начать во время записи — отказ до выгрузки движка")
    @MainActor
    func engineSwapIsRefusedWhileRecording() async {
        let rig = Rig()
        await rig.coordinator.beginRecording()

        #expect(rig.coordinator.beginEngineSwap() == false)

        await rig.coordinator.finishRecording()
        #expect(rig.engine.transcribeCallCount == 1)
    }

    /// Провал `prepare()` оставляет конвейер с прежним, уже выгруженным движком (осознанная
    /// цена порядка «сначала освободить память», Plan Risk 2). Отказ обязан случиться **до**
    /// записи, а не после того, как человек договорил.
    @Test("неготовый движок отклоняет запись до её начала, а не роняет расшифровку после")
    @MainActor
    func recordingIsRefusedWhenTheEngineIsNotReady() async {
        let rig = Rig()
        rig.engine.isReady = false

        await rig.coordinator.beginRecording()

        #expect(rig.capture.startCallCount == 0)
        #expect(rig.engine.transcribeCallCount == 0)
        #expect(rig.notifications.isEmpty == false)
    }
}
