//
//  WelcomeStepLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты текстов первого экрана онбординга.
///
/// До появления перевода (Task 10) «No account, no upload, no server» было правдой для всего
/// приложения; после — только для обычной диктовки. Тест ловит именно регресс формулировки:
/// если кто-то вернёт строку к безусловной версии, приложение снова обещает то, что About уже
/// не подтверждает (анти-паттерн «обещать тишину, которую соседний экран опроверг»,
/// `.planning/memory/learnings.md`).
@Suite("Экран приветствия (WelcomeStepLogic)")
struct WelcomeStepLogicTests {
    @Test("обещание про голос остаётся дословным и безусловным — про перевод сказано не здесь")
    func promiseStaysUnconditional() {
        #expect(WelcomeStepLogic.promise == "Your voice never leaves your Mac.")
    }

    @Test("объяснение честно оговаривает перевод, а не повторяет старое «no server» без условий")
    func explanationCaveatsTranslation() {
        let text = WelcomeStepLogic.explanation

        #expect(text.contains("No account"))
        #expect(text.contains("no upload"))
        #expect(text.contains("no server"))
        #expect(text.contains("unless you turn on translation"), "иначе обещание не сужено там, где это уже не правда")
    }

    @Test("заголовок экрана не пуст")
    func headlineIsNotEmpty() {
        #expect(!WelcomeStepLogic.headline.isEmpty)
    }
}
