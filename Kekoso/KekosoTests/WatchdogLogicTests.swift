//
//  WatchdogLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

/// Тесты чистого предиката `WatchdogLogic.isMouseButtonHeld` (находка ревью, раунд 3): до
/// выноса он жил приватным методом внутри `EventTapHotkeyMonitor+Watchdog.swift`, файла,
/// не участвующего ни в одном тесте, и мутация `== .mouse` в `!= .mouse` либо подмена
/// `.mouseButton(number)` на `.key(number)` тихо отключила бы мышиный дозор навсегда либо
/// включила бы его для клавиатурных сессий, — ни один прогон тестов этого бы не заметил.
@Suite("Дозор (WatchdogLogic)")
struct WatchdogLogicTests {
    @Test("кнопка занята значением .mouse — held")
    func heldWhenBoundToMouseAction() {
        let pendingSuppressions: [PressKey: ShortcutAction] = [.mouseButton(2): .mouse]

        #expect(WatchdogLogic.isMouseButtonHeld(number: 2, pendingSuppressions: pendingSuppressions))
    }

    @Test("кнопка занята другим действием — не held")
    func notHeldWhenBoundToAnotherAction() {
        // Само по себе не должно происходить в реальных данных (мышь может держать только
        // .mouse), но предикат обязан быть строгим по значению, а не просто «есть запись».
        let pendingSuppressions: [PressKey: ShortcutAction] = [.mouseButton(2): .cancelRecording]

        #expect(!WatchdogLogic.isMouseButtonHeld(number: 2, pendingSuppressions: pendingSuppressions))
    }

    @Test("кнопка свободна (нет записи вовсе) — не held")
    func notHeldWhenFree() {
        #expect(!WatchdogLogic.isMouseButtonHeld(number: 2, pendingSuppressions: [:]))
    }

    @Test("занята другая кнопка мыши — запрошенный номер не held")
    func notHeldWhenDifferentButtonIsHeld() {
        let pendingSuppressions: [PressKey: ShortcutAction] = [.mouseButton(3): .mouse]

        #expect(!WatchdogLogic.isMouseButtonHeld(number: 2, pendingSuppressions: pendingSuppressions))
    }

    @Test("клавиатурная запись под тем же числом не путается с мышиной кнопкой — разные пространства ключей")
    func notHeldWhenSameNumberIsKeyboardKey() {
        // .key(2) — клавиатурный keyCode 2, не кнопка мыши 2. PressKey не даёт им столкнуться
        // в одном словаре именно ради этого различия.
        let pendingSuppressions: [PressKey: ShortcutAction] = [.key(2): .mouse]

        #expect(!WatchdogLogic.isMouseButtonHeld(number: 2, pendingSuppressions: pendingSuppressions))
    }
}

/// Тесты правила «нужен ли дозор». Отдельный сьют от предиката занятости кнопки: правила
/// разные и ошибались в них по-разному — предикат отвечал на вопрос «стартовать ли», а
/// использовался как ответ на «держать ли».
@Suite("Дозор — нужен ли он идущему действию (WatchdogLogic)")
struct WatchdogNeedTests {
    @Test("push-to-talk и мышь сторожатся: их завершение зависит от события отпускания")
    func actionsThatDependOnReleaseAreWatched() {
        #expect(WatchdogLogic.needsWatchdog(activeAction: .pushToTalk))
        #expect(WatchdogLogic.needsWatchdog(activeAction: .mouse))
    }

    @Test("переключатель и отмена не сторожатся — им нечего ждать")
    func actionsThatEndOnTheirOwnAreNotWatched() {
        #expect(!WatchdogLogic.needsWatchdog(activeAction: .toggleRecording))
        #expect(!WatchdogLogic.needsWatchdog(activeAction: .cancelRecording))
    }

    @Test("вне записи дозор не нужен")
    func idleNeedsNoWatchdog() {
        #expect(!WatchdogLogic.needsWatchdog(activeAction: nil))
    }
}
