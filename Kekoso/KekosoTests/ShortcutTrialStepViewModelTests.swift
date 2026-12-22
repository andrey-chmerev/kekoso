//
//  ShortcutTrialStepViewModelTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты экрана пробы хоткея — момента «оно работает». Проверяется условие открытия ворот
/// и то, что каждая неполадка конвейера превращается здесь в понятный текст: это последнее
/// место, где её ещё можно исправить, не выходя из онбординга. Полный проход с живым
/// микрофоном и моделью — ручная проверка (plan.md, задача 28).
@Suite("Экран пробы хоткея (ShortcutTrialStepLogic)")
struct ShortcutTrialStepViewModelTests {
    // MARK: - Ворота

    @Test("до первого распознавания завершить онбординг нельзя")
    func cannotCompleteBeforeAnyRecognition() {
        #expect(!ShortcutTrialStepLogic.canComplete(recognisedText: nil))
    }

    @Test("пустое или пробельное распознавание воротами не считается")
    func blankRecognitionDoesNotCount() {
        #expect(!ShortcutTrialStepLogic.canComplete(recognisedText: ""))
        #expect(!ShortcutTrialStepLogic.canComplete(recognisedText: "   \n "))
    }

    @Test("непустой распознанный текст открывает завершение")
    func realRecognitionOpensTheGate() {
        #expect(ShortcutTrialStepLogic.canComplete(recognisedText: "проверка связи"))
    }

    // MARK: - Подсказка

    @Test("подсказка учит одному жесту — Toggle, без ветвления по режиму")
    func hintTeachesTheToggleGesture() {
        #expect(ShortcutTrialStepLogic.hintPrefix == "Tap")
        #expect(ShortcutTrialStepLogic.hintSuffix.contains("again"))
    }

    @Test("подсказка не называет клавишу словами — между частями стоит её значок")
    func hintLeavesTheKeyToTheKeycap() {
        let text = ShortcutTrialStepLogic.hintPrefix + ShortcutTrialStepLogic.hintSuffix
        #expect(!text.contains("Command"))
    }

    @Test("пустой слот Toggle честно говорит об этом и отправляет в настройки")
    func unassignedHintPointsToConfiguration() {
        #expect(ShortcutTrialStepLogic.unassignedHint.contains("isn’t assigned"))
        #expect(ShortcutTrialStepLogic.unassignedHint.contains("Configuration"))
    }

    // MARK: - Ошибки

    @Test("каждая неполадка получает свой текст")
    func everyFailureHasItsOwnText() {
        let texts = [
            ShortcutTrialStepLogic.errorText(for: .tooShort),
            ShortcutTrialStepLogic.errorText(for: .silence),
            ShortcutTrialStepLogic.errorText(for: .microphoneUnavailable),
            ShortcutTrialStepLogic.errorText(for: .engineNotReady)
        ]

        #expect(Set(texts).count == texts.count)
        #expect(texts.allSatisfy { !$0.isEmpty })
    }

    @Test("тексты пробы не отправляют человека в History — её для него ещё не существует")
    func trialTextsDoNotMentionHistory() {
        let failures: [ShortcutTrialFailure] = [.tooShort, .silence, .microphoneUnavailable, .engineNotReady]

        for failure in failures {
            #expect(!ShortcutTrialStepLogic.errorText(for: failure).contains("History"))
        }
    }

    @Test("короткое нажатие объясняется действием, а не удержанием клавиши")
    func tooShortIsExplainedAsAnAction() {
        let text = ShortcutTrialStepLogic.errorText(for: .tooShort)

        #expect(!text.contains("Keep the key down"))
        #expect(!text.contains("invalidAudioData"))
        #expect(text.contains("tap it again"))
    }

    @Test("неготовые микрофон и модель отправляют на конкретный предыдущий шаг")
    func setupFailuresPointBackToTheStepThatFixesThem() {
        #expect(ShortcutTrialStepLogic.errorText(for: .microphoneUnavailable).contains("permission"))
        #expect(ShortcutTrialStepLogic.errorText(for: .engineNotReady).contains("download"))
    }
}
