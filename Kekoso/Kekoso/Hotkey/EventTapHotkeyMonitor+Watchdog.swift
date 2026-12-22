//
//  EventTapHotkeyMonitor+Watchdog.swift
//  Kekoso
//

import CoreGraphics
import Foundation
import os

/// Дозор физического состояния клавиши и кнопки мыши.
///
/// Отдельным файлом, а не блоком в `EventTapHotkeyMonitor.swift`: тот уже держит установку
/// тапа, разбор событий, парную супрессию и живучесть, и упёрся в предел длины, который
/// держит swiftlint. Дробление по темам — тот же приём, что `AppEnvironment+Recording`
/// и `ConfigurationView+Appearance`: дозор это законченная тема, и читать его отдельно можно.
///
/// **Зачем дозор вообще.** Событие отпускания теряется как минимум четырьмя способами: тап
/// отключили, чужой тап встал впереди в цепочке, экран заблокировали, машина проснулась. Во
/// всех четырёх запись осталась бы идти вечно, а микрофон — писать. Вместо четырёх частных
/// заплаток — одно обращение к авторитетному источнику: система знает, зажата клавиша прямо
/// сейчас или нет.

extension EventTapHotkeyMonitor {
    /// Включает или гасит дозор по текущему действию. Зовётся из монитора после каждого
    /// решения машины состояний.
    ///
    /// **«Заводить ли дозор» и «держать ли заведённый» — разные вопросы, и путать их опасно.**
    /// Завести мышиный дозор имеет смысл только в фазе хвата, то есть пока кнопка зажата, —
    /// для этого и нужен `isMouseButtonHeld()`. А вот гасить уже идущий дозор по тому же
    /// признаку нельзя: первый же его синтетический тик чистит учёт нажатий (иначе тот врёт
    /// про зажатую кнопку, REV-16), после чего признак становится ложным — и дозор погасил бы
    /// сам себя вместе с потолком длительности, оставив сессию вообще без страховки. Ровно та
    /// дыра, ради которой потолок и заводился. По той же причине гейт не смотрит на актуальное
    /// назначение: сменить мышиный слот посреди хвата разрешено (R9) и не должно снимать
    /// защиту с уже идущей сессии — кнопка, которой она начата, зафиксирована в замыкании
    /// дозора при старте.
    ///
    /// Поэтому условие остановки — только «сессия, за которой стоило следить, кончилась».
    func syncPushToTalkWatchdog() {
        let needsWatch = WatchdogLogic.needsWatchdog(activeAction: activeAction)
        guard needsWatch else {
            stopPushToTalkWatchdog()
            return
        }
        guard pushToTalkWatchdogTimer == nil else { return }

        if activeAction == .pushToTalk {
            startPushToTalkWatchdog()
        } else if isMouseButtonHeld() {
            startMouseGripWatchdog()
        }
    }

    /// Занята ли **прямо сейчас, по актуальному назначению** кнопка мыши мышиным действием.
    /// Годится только для решения «стартовать ли дозор» сразу после события в
    /// `syncPushToTalkWatchdog` — в этот момент `bindings` и только что случившееся событие
    /// синхронны по построению, перечитывать назначение безопасно. Для проверки внутри уже
    /// идущего дозора это не годится (REV-17) — там кнопка, которой начата сессия, зафиксирована
    /// параметром `pressKey`, захваченным замыканием `startWatchdog` на момент старта, и период
    /// опроса передаёт номер именно оттуда, а не отсюда.
    private func isMouseButtonHeld() -> Bool {
        guard let number = mouseButtonNumber() else { return false }
        return WatchdogLogic.isMouseButtonHeld(number: number, pendingSuppressions: pendingSuppressions)
    }

    private func startPushToTalkWatchdog() {
        guard let keyCode = pushToTalkKeyCode() else { return }
        let maxDuration = keyCode == HotkeyKeyCode.function ? Self.maxFnPushToTalkDuration : nil
        startWatchdog(
            action: .pushToTalk, pressKey: .key(keyCode),
            description: HotkeyKeyCode.displayName(forKeyCode: keyCode), maxDuration: maxDuration
        ) {
            !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode))
        }
    }

    private func startMouseGripWatchdog() {
        guard let number = mouseButtonNumber() else { return }
        startWatchdog(
            action: .mouse, pressKey: .mouseButton(number),
            description: "mouse button \(number)", maxDuration: Self.maxMouseGripDuration
        ) {
            guard let button = CGMouseButton(rawValue: UInt32(number)) else { return false }
            return !CGEventSource.buttonState(.combinedSessionState, button: button)
        }
    }

    /// Общий цикл обоих дозоров: опрос физического состояния плюс, если задана `maxDuration`,
    /// страховка максимальной длительности.
    ///
    /// `pressKey` — кнопка/клавиша, которой начата отслеживаемая сессия, зафиксированная здесь
    /// один раз и переданная обоим таймерам через захват замыканием (не через перечитывание
    /// `bindings` на каждый тик, REV-17): назначение можно сменить прямо во время хвата, это не
    /// должно погасить защиту уже идущей сессии, а `pendingSuppressions`, которую чистит потолок
    /// длительности, обязана адресовать именно ту кнопку, которой сессия была начата, а не ту,
    /// что назначена в момент срабатывания страховки.
    private func startWatchdog(
        action: ShortcutAction, pressKey: PressKey, description: String, maxDuration: TimeInterval?,
        isReleased: @escaping () -> Bool
    ) {
        stopPushToTalkWatchdog()
        pushToTalkWatchdogTimer = Timer.scheduledTimer(
            withTimeInterval: Self.pushToTalkWatchdogInterval, repeats: true
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.checkWatchdog(
                    action: action, pressKey: pressKey, description: description, isReleased: isReleased
                )
            }
        }
        guard let maxDuration else { return }
        maxDurationSafetyTimer = Timer.scheduledTimer(withTimeInterval: maxDuration, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.abortActiveSession(pressKey: pressKey, reason: "\(description) hit the max-duration safety net")
            }
        }
    }

    /// Гасит дозор и страховку длительности. Зовётся и из монитора, когда тап снимается.
    func stopPushToTalkWatchdog() {
        pushToTalkWatchdogTimer?.invalidate()
        pushToTalkWatchdogTimer = nil
        maxDurationSafetyTimer?.invalidate()
        maxDurationSafetyTimer = nil
    }

    /// `action != .mouse || WatchdogLogic.isMouseButtonHeld(number: …)`: между тиками кнопка
    /// могла отпуститься тапом, а `activeAction` остаётся `.mouse` до второго клика — опрос тут
    /// уже неуместен. Проверка идёт по `pressKey`, зафиксированному на старте дозора, а не по
    /// текущему `bindings` (REV-17).
    ///
    /// Синтетическое отпускание ниже чистит `pendingSuppressions[pressKey]` тем же движением,
    /// что и настоящий парный `up` в `respondToPairedEvent` (REV-16, п.1) — без этого
    /// `WatchdogLogic.isMouseButtonHeld` продолжал бы врать, что кнопка зажата, даже после того,
    /// как машина классифицировала это отпускание как тап (`isMouseAwaitingSecondClick = true`)
    /// и сессию не закрыла: `activeAction` остаётся `.mouse`, дозор не гаснет и молотит по этому
    /// же no-op на каждом следующем тике.
    private func checkWatchdog(
        action: ShortcutAction, pressKey: PressKey, description: String, isReleased: () -> Bool
    ) {
        guard activeAction == action, action != .mouse || isStillHeld(pressKey) else {
            stopPushToTalkWatchdog()
            return
        }
        guard isReleased() else { return }
        logger.warning("\(description, privacy: .public) released without a matching up event, ending session")
        pendingSuppressions.removeValue(forKey: pressKey)
        perform(.key(action: action, isPressed: false), at: ProcessInfo.processInfo.systemUptime)
    }

    /// Обёртка над `WatchdogLogic.isMouseButtonHeld` для случая, когда `pressKey` — не мышиная
    /// кнопка (Push to Talk): для клавиатуры фаза «жду второй клик» не существует, эта ветка
    /// вызывающему не нужна, но `checkWatchdog` устроен общим циклом для обоих дозоров и должен
    /// оставаться безопасным для обоих `pressKey`.
    private func isStillHeld(_ pressKey: PressKey) -> Bool {
        guard case .mouseButton(let number) = pressKey else { return true }
        return WatchdogLogic.isMouseButtonHeld(number: number, pendingSuppressions: pendingSuppressions)
    }

    private func pushToTalkKeyCode() -> Int? {
        switch bindings.bindings[.pushToTalk] {
        case .modifier(let keyCode), .combination(let keyCode, _):
            return keyCode
        default:
            return nil
        }
    }

    private func mouseButtonNumber() -> Int? {
        guard case .mouseButton(let number) = bindings.bindings[.mouse] else { return nil }
        return number
    }
}

/// Идентификатор клавиши или кнопки мыши для парной супрессии — разные пространства целых
/// чисел, `enum` не даёт им столкнуться в одном словаре.
