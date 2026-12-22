//
//  ShortcutStateMachineTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты машины состояний четырёх действий (`ShortcutStateMachine`). Воспроизводит все
/// инварианты тестов прежней машины одного хоткея применительно к Toggle Recording, Push to
/// Talk и Cancel Recording, и добавляет тесты нового поведения мышиного слота (R7, AC5, AC6). Сам
/// `CGEventTap` за протоколом и в тестах не участвует — машина чистая и не знает о железе.
@Suite("Хоткей (ShortcutStateMachine)")
struct ShortcutStateMachineTests {
    // MARK: - Push to Talk

    @Test("зажатие даёт start, отпускание — сначала таймер, и только потом end")
    func pushToTalkStartsAndEnds() {
        var machine = ShortcutStateMachine()

        let down = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0)
        #expect(down.effects == [.start(session: 1, action: .pushToTalk)])
        #expect(down.consumesEvent)
        #expect(machine.isRecording)

        let up = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 1)
        #expect(up.effects == [.scheduleReleaseCheck(after: ShortcutStateMachine.chatterWindow)])
        #expect(up.consumesEvent)
        #expect(machine.isRecording, "до подтверждения отпускания запись ещё идёт")

        let settled = machine.handle(.releaseSettled, at: 1.05)
        #expect(settled.effects == [.end(session: 1)])
        #expect(!machine.isRecording)
    }

    @Test("дребезг клавиши Push to Talk не превращает зажатие в мгновенный старт-стоп")
    func pushToTalkAbsorbsChatter() {
        var machine = ShortcutStateMachine()

        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0)
        _ = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 0.004)

        let bounceBack = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0.008)
        #expect(bounceBack.effects == [.cancelReleaseCheck], "новой сессии быть не должно")
        #expect(machine.isRecording)
        #expect(machine.currentSession == 1, "сессия та же самая, а не вторая")

        // Запоздавший таймер после снятого дребезга ничего не завершает.
        let staleSettle = machine.handle(.releaseSettled, at: 0.05)
        #expect(staleSettle.effects.isEmpty)
        #expect(machine.isRecording)
    }

    @Test("повторное нажатие Push to Talk при уже идущей записи не порождает вторую сессию")
    func pushToTalkIgnoresRepeatedDown() {
        var machine = ShortcutStateMachine()

        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0)
        let repeated = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0.2)

        #expect(repeated.effects.isEmpty)
        #expect(repeated.consumesEvent, "клавиша всё равно наша и в чужое приложение не уходит")
        #expect(machine.currentSession == 1)
    }

    @Test("отпускание Push to Talk вне записи не завершает несуществующую сессию")
    func pushToTalkIgnoresUpWhenIdle() {
        var machine = ShortcutStateMachine()

        let up = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 0)

        #expect(up.effects.isEmpty)
        #expect(up.consumesEvent)
    }

    // MARK: - Toggle Recording

    @Test("в Toggle одна и та же клавиша включает и выключает запись")
    func toggleStartsAndStops() {
        var machine = ShortcutStateMachine()

        let first = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0)
        #expect(first.effects == [.start(session: 1, action: .toggleRecording)])
        #expect(machine.isRecording)

        _ = machine.handle(.key(action: .toggleRecording, isPressed: false), at: 0.1)
        #expect(machine.isRecording, "отпускание в Toggle ничего не решает")

        let second = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 2)
        #expect(second.effects == [.end(session: 1)])
        #expect(!machine.isRecording)
    }

    @Test("в Toggle дребезг не выключает запись сразу после включения")
    func toggleIgnoresChatter() {
        var machine = ShortcutStateMachine()

        _ = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0)
        let bounce = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0.01)

        #expect(bounce.effects.isEmpty)
        #expect(bounce.consumesEvent)
        #expect(machine.isRecording)
    }

    @Test("отпускание в Toggle съедается, чтобы клавиша не сработала в активном приложении")
    func toggleConsumesRelease() {
        var machine = ShortcutStateMachine()

        let up = machine.handle(.key(action: .toggleRecording, isPressed: false), at: 0)

        #expect(up.consumesEvent)
        #expect(up.effects.isEmpty)
    }

    // MARK: - Translate Dictation

    @Test("Translate Dictation — та же клавиша включает и выключает запись, как Toggle (R11)")
    func translateDictationStartsAndStops() {
        var machine = ShortcutStateMachine()

        let down = machine.handle(.key(action: .translateDictation, isPressed: true), at: 0)
        #expect(down.effects == [.start(session: 1, action: .translateDictation)])
        #expect(machine.isRecording)

        let secondDown = machine.handle(.key(action: .translateDictation, isPressed: true), at: 2)
        #expect(secondDown.effects == [.end(session: 1)])
        #expect(!machine.isRecording)
    }

    @Test("Toggle Recording во время сессии перевода съедается, не заводя вторую сессию")
    func toggleDuringTranslationSessionIsIgnored() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .translateDictation, isPressed: true), at: 0)

        let foreignDown = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0.1)

        #expect(foreignDown.effects.isEmpty, "toggleRecording не владеет этой сессией — эффектов быть не должно")
        #expect(foreignDown.consumesEvent, "клавиша всё равно наша и в чужое приложение не уходит")
        #expect(machine.isRecording, "сессия перевода не должна оборваться чужим действием")
        #expect(machine.currentSession == 1)
    }

    @Test("Translate Dictation во время обычной сессии Toggle съедается, не заводя вторую сессию")
    func translateDictationDuringToggleSessionIsIgnored() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0)

        let foreignDown = machine.handle(.key(action: .translateDictation, isPressed: true), at: 0.1)

        #expect(foreignDown.effects.isEmpty, "translateDictation не владеет этой сессией — эффектов быть не должно")
        #expect(foreignDown.consumesEvent)
        #expect(machine.isRecording, "сессия Toggle не должна оборваться чужим действием")
        #expect(machine.currentSession == 1)
    }

    // MARK: - Cancel Recording

    @Test("Cancel во время записи отменяет её и не доходит до активного приложения")
    func cancelCancelsWhileRecording() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0)

        let cancel = machine.handle(.key(action: .cancelRecording, isPressed: true), at: 0.5)

        #expect(cancel.effects == [.cancel(session: 1)])
        #expect(cancel.consumesEvent)
        #expect(!machine.isRecording)
    }

    @Test("Cancel во время сессии перевода отменяет её так же, как обычную сессию Toggle")
    func cancelCancelsWhileTranslationSession() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .translateDictation, isPressed: true), at: 0)

        let cancel = machine.handle(.key(action: .cancelRecording, isPressed: true), at: 0.5)

        #expect(cancel.effects == [.cancel(session: 1)])
        #expect(cancel.consumesEvent)
        #expect(!machine.isRecording)
    }

    @Test("Cancel вне записи проходит насквозь — глобально проглоченный Esc сломал бы систему")
    func cancelPassesThroughWhenIdle() {
        var machine = ShortcutStateMachine()

        let cancel = machine.handle(.key(action: .cancelRecording, isPressed: true), at: 0)

        #expect(cancel.effects.isEmpty)
        #expect(!cancel.consumesEvent)
    }

    @Test("отпускание Cancel всегда проходит насквозь, даже сразу после отмены записи")
    func cancelReleaseAlwaysPassesThrough() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0)
        _ = machine.handle(.key(action: .cancelRecording, isPressed: true), at: 0.5)

        let release = machine.handle(.key(action: .cancelRecording, isPressed: false), at: 0.51)

        #expect(release.effects.isEmpty)
        #expect(!release.consumesEvent)
    }

    @Test("после отмены по Cancel отпускание клавиши Push to Talk не завершает уже отменённую сессию")
    func releaseAfterCancelDoesNotEnd() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0)
        _ = machine.handle(.key(action: .cancelRecording, isPressed: true), at: 0.5)

        let up = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 0.6)
        let settled = machine.handle(.releaseSettled, at: 0.7)

        #expect(up.effects.isEmpty)
        #expect(settled.effects.isEmpty)
    }

    // MARK: - Токены сессий

    @Test("каждая новая запись получает свой токен — устаревший stop не убьёт новую сессию")
    func sessionTokensAreUnique() {
        var machine = ShortcutStateMachine()

        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0)
        _ = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 0.5)
        let firstEnd = machine.handle(.releaseSettled, at: 0.6)

        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 1)
        _ = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 1.5)
        let secondEnd = machine.handle(.releaseSettled, at: 1.6)

        #expect(firstEnd.effects == [.end(session: 1)])
        #expect(secondEnd.effects == [.end(session: 2)])
    }

    // MARK: - Смена настроек и независимость действий

    @Test(
        """
        у машины нет конфигурации: назначения живут в ShortcutBindings снаружи, поэтому смена \
        настроек физически не может оборвать идущую запись
        """
    )
    func noBindingsFieldToDisturbRecording() {
        var machine = ShortcutStateMachine()

        let start = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0)
        #expect(start.effects == [.start(session: 1, action: .toggleRecording)])

        // «Смена настроек» здесь эмулируется единственным способом, которым она вообще может
        // повлиять на машину — через новые события, приходящие уже с других действий. Сама
        // машина `ShortcutBindings`/`ShortcutAction` в качестве конфигурации не хранит.
        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0.1)
        _ = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 0.2)
        _ = machine.handle(.key(action: .mouse, isPressed: true), at: 0.3)
        _ = machine.handle(.key(action: .mouse, isPressed: false), at: 0.32)

        #expect(machine.isRecording, "идущая запись Toggle не должна быть задета чужими действиями")
        #expect(machine.currentSession == 1)

        let stop = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 1)
        #expect(stop.effects == [.end(session: 1)])
    }

    @Test("Push to Talk и Toggle назначены на разные клавиши и не мешают друг другу")
    func pushToTalkAndToggleDoNotInterfere() {
        var machine = ShortcutStateMachine()

        // Toggle стартует запись — Push to Talk посреди неё не имеет никакого эффекта.
        _ = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0)
        let foreignDown = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0.1)
        let foreignUp = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 0.2)

        #expect(foreignDown.effects.isEmpty)
        #expect(foreignDown.consumesEvent)
        #expect(foreignUp.effects.isEmpty)
        #expect(foreignUp.consumesEvent)
        #expect(machine.isRecording)
        #expect(machine.currentSession == 1)

        let stop = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 1)
        #expect(stop.effects == [.end(session: 1)])
        #expect(!machine.isRecording)

        // И наоборот: Push to Talk стартует запись — Toggle посреди неё её не переключает.
        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 2)
        let toggleDuringPTT = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 2.1)
        #expect(toggleDuringPTT.effects.isEmpty)
        #expect(machine.isRecording)
        #expect(machine.currentSession == 2)

        _ = machine.handle(.key(action: .pushToTalk, isPressed: false), at: 3)
        let pttEnd = machine.handle(.releaseSettled, at: 3.1)
        #expect(pttEnd.effects == [.end(session: 2)])
    }

    // Мышиный слот и безусловный обрыв — в `extension` ниже: тело этой структуры уже задело
    // предел swiftlint (`type_body_length` ≤ 300) после добавления шестого действия (R11), а
    // `extension` в том же файле считается отдельным телом — тот же приём, что применён рядом
    // в `+Watchdog.swift`, только между `extension` и файлом, а не между двумя файлами.
}

extension ShortcutStateMachineTests {
    // MARK: - Мышиный слот

    @Test("нажатие кнопки мыши начинает запись немедленно, не дожидаясь решения тап/хват")
    func mouseDownStartsRecordingImmediately() {
        var machine = ShortcutStateMachine()

        let down = machine.handle(.key(action: .mouse, isPressed: true), at: 0)

        #expect(down.effects == [.start(session: 1, action: .mouse)])
        #expect(down.consumesEvent)
        #expect(machine.isRecording)
    }

    @Test("щелчок мыши короче порога — это тап: запись продолжается, второй щелчок её останавливает")
    func mouseTapContinuesUntilSecondClick() {
        var machine = ShortcutStateMachine()

        _ = machine.handle(.key(action: .mouse, isPressed: true), at: 0)
        let firstUp = machine.handle(.key(action: .mouse, isPressed: false), at: 0.1)

        #expect(firstUp.effects.isEmpty, "тап не завершает запись")
        #expect(firstUp.consumesEvent)
        #expect(machine.isRecording)
        #expect(machine.currentSession == 1)

        let secondDown = machine.handle(.key(action: .mouse, isPressed: true), at: 0.6)
        #expect(secondDown.effects == [.end(session: 1)])
        #expect(secondDown.consumesEvent)
        #expect(!machine.isRecording)

        // Отпускание второго клика уже ничего не завершает, но клавиша наша — событие съедается.
        let secondUp = machine.handle(.key(action: .mouse, isPressed: false), at: 0.65)
        #expect(secondUp.effects.isEmpty)
        #expect(secondUp.consumesEvent)
    }

    @Test("удержание мыши дольше порога — это хват: запись останавливается на отпускании")
    func mouseGripEndsOnRelease() {
        var machine = ShortcutStateMachine()

        _ = machine.handle(.key(action: .mouse, isPressed: true), at: 0)
        let up = machine.handle(.key(action: .mouse, isPressed: false), at: 0.4)

        #expect(up.effects == [.end(session: 1)], "удержание 400 мс завершает запись на отпускании")
        #expect(up.consumesEvent)
        #expect(!machine.isRecording)
    }

    @Test("отпускание ровно на границе порога тап/хват — это хват, а не тап (граница включительная)")
    func mouseReleaseExactlyAtTapWindowIsGrip() {
        var machine = ShortcutStateMachine()

        _ = machine.handle(.key(action: .mouse, isPressed: true), at: 0)
        let up = machine.handle(.key(action: .mouse, isPressed: false), at: ShortcutTiming.tapWindow)

        #expect(up.effects == [.end(session: 1)], "отпускание ровно на пороге трактуется как хват")
        #expect(up.consumesEvent)
        #expect(!machine.isRecording)
    }

    @Test("повторное нажатие мыши при уже идущей записи не порождает вторую сессию")
    func mouseIgnoresRepeatedDownWhileRecordingViaAnotherAction() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .toggleRecording, isPressed: true), at: 0)

        let mouseDown = machine.handle(.key(action: .mouse, isPressed: true), at: 0.1)

        #expect(mouseDown.effects.isEmpty)
        #expect(mouseDown.consumesEvent)
        #expect(machine.currentSession == 1)
    }

    @Test("каждый цикл мыши получает свой токен сессии")
    func mouseSessionTokensAreUnique() {
        var machine = ShortcutStateMachine()

        _ = machine.handle(.key(action: .mouse, isPressed: true), at: 0)
        let firstEnd = machine.handle(.key(action: .mouse, isPressed: false), at: 0.4)

        _ = machine.handle(.key(action: .mouse, isPressed: true), at: 1)
        let secondEnd = machine.handle(.key(action: .mouse, isPressed: false), at: 1.4)

        #expect(firstEnd.effects == [.end(session: 1)])
        #expect(secondEnd.effects == [.end(session: 2)])
    }

    // MARK: - Безусловный обрыв (REV-16)

    @Test("обрыв во время Push to Talk безусловно закрывает сессию эффектом end")
    func abortDuringPushToTalkEndsSession() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .pushToTalk, isPressed: true), at: 0)

        let aborted = machine.abortActiveSession()

        #expect(aborted == ShortcutOutcome(effects: [.end(session: 1)], consumesEvent: false))
        #expect(!machine.isRecording)
        #expect(machine.currentSession == nil)
    }

    @Test("обрыв во время мышиного хвата безусловно закрывает сессию эффектом end")
    func abortDuringMouseGripEndsSession() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .mouse, isPressed: true), at: 0)

        let aborted = machine.abortActiveSession()

        #expect(aborted == ShortcutOutcome(effects: [.end(session: 1)], consumesEvent: false))
        #expect(!machine.isRecording)
    }

    @Test(
        """
        обрыв в состоянии «жду второй щелчок» закрывает сессию — та самая фаза, в которой \
        обычное отпускание (перепутанное с синтетическим дозором) намеренно no-op (REV-16)
        """
    )
    func abortDuringAwaitingSecondClickEndsSession() {
        var machine = ShortcutStateMachine()
        _ = machine.handle(.key(action: .mouse, isPressed: true), at: 0)
        // Короткое отпускание — тап, машина уходит в «жду второй щелчок» и обычный вход
        // отпускания той же кнопки после этого — no-op (проверено в mouseTapContinuesUntilSecondClick).
        _ = machine.handle(.key(action: .mouse, isPressed: false), at: 0.1)
        #expect(machine.isRecording, "предпосылка: тап не завершает запись")

        let aborted = machine.abortActiveSession()

        #expect(aborted == ShortcutOutcome(effects: [.end(session: 1)], consumesEvent: false))
        #expect(!machine.isRecording)
        #expect(machine.currentSession == nil)
    }

    @Test("обрыв вне записи — безвредный no-op")
    func abortWhenIdleIsNoOp() {
        var machine = ShortcutStateMachine()

        let aborted = machine.abortActiveSession()

        #expect(aborted == nil)
        #expect(!machine.isRecording)
    }
}
