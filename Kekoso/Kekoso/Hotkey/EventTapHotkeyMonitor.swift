//
//  EventTapHotkeyMonitor.swift
//  Kekoso
//

import ApplicationServices
import CoreGraphics
import Foundation
import os

/// Реализация `HotkeyMonitor` на `CGEventTap`.
///
/// Тап стоит на `.cgSessionEventTap`/`.headInsertEventTap`/`.defaultTap` — событие можно съесть,
/// вернув `nil`. Маска — `flagsChanged | keyDown | keyUp | otherMouseDown | otherMouseUp`: первые
/// три — модификатор/комбинация/Esc, последние два — мышиный слот. Разбор передан
/// `ShortcutMatchLogic`/`ShortcutStateMachine`; здесь — то, что тестами не проверить: установка
/// тапа, съедание событий, отсев синтетических, парная супрессия down/up, дозор, живучесть.
///
/// **Разрешения.** Проверено (2026-08-17): `.flagsChanged` в `.defaultTap` требует только
/// Accessibility. Про мышь — см. Research Flag: нечем подтвердить.
///
/// **Живучесть.** Не-nil тап ≠ работающий тап: `.tapDisabledByTimeout`/`.tapDisabledByUserInput`
/// обрабатываются оба, плюс раз в `healthCheckInterval` проверяется `CGEvent.tapIsEnabled` (TCC
/// после переподписи бинарника ломает тап немо). У push-to-talk/мыши отключение тапа теряет
/// отпускание безвозвратно, поэтому `tapDisabled*` принудительно завершает такую сессию.
///
/// **Парная супрессия.** Решение «съесть или пропустить» принимается на `down` и хранится до
/// парного `up`, а не пересчитывается заново — иначе смена назначений посреди удержания могла
/// бы съесть `down`, но пропустить `up`, и в чужом приложении осталась бы зажатая клавиша
/// (Pitfall 3, research.md).
///
/// **Дозор push-to-talk и мышиного хвата.** Раз в `pushToTalkWatchdogInterval` сверяется
/// физическое состояние (`keyState`/`buttonState`) с назначенной клавишей/кнопкой; отпущена,
/// а парный `keyUp`/`otherMouseUp` не пришёл (отключённый тап, чужой тап впереди в цепочке —
/// REV-2, блокировка экрана) — запись завершается принудительно. Мышиный дозор идёт только в
/// фазе хвата, не тапа: машина фазу не отдаёт наружу, поэтому `isMouseButtonHeld()` читает её
/// бухгалтерией парной супрессии — жива ли в `pendingSuppressions` `.mouseButton(N) → .mouse`.
///
/// **Research Flag [build], зафиксировано 24.08.2026:** нет мыши с кнопками 2+ на машине сборки,
/// поэтому не проверены ни (а) Input Monitoring для мыши, ни (б) её прохождение сквозь Secure
/// Input. (в) `keyState` для Fn (0x3F) проверено только синтетически, не для физического Fn
/// (тот приходит `flagsChanged`, не `keyDown`/`keyUp`, нажать нечем) — отсюда `maxFnPushToTalkDuration`.
/// (г, REV-2) `buttonState` для кнопок 3+ не проверено вовсе — отсюда безусловный
/// `maxMouseGripDuration`.
@MainActor
final class EventTapHotkeyMonitor: HotkeyMonitor {
    /// Период проверки живости тапа.
    static let healthCheckInterval: TimeInterval = 2

    /// Период сверки физического состояния клавиши push-to-talk с `keyState`.
    static let pushToTalkWatchdogInterval: TimeInterval = 0.25

    /// Страховка для Fn (Research Flag «в»): максимальная длительность сессии push-to-talk.
    static let maxFnPushToTalkDuration: TimeInterval = 120

    /// Страховка мышиного хвата (Research Flag «г», REV-2): безусловная, не только для Fn-класса.
    static let maxMouseGripDuration: TimeInterval = 120

    var onPressStart: ((ShortcutAction) -> Bool)?
    var onPressEnd: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCallRecordingToggle: (() -> Void)?

    // Пять членов ниже — без `private`: дозор вынесен в `EventTapHotkeyMonitor+Watchdog.swift`,
    // а Swift не пускает расширение из другого файла к приватным членам (тот же случай, что
    // `AppEnvironment.panel`/`hotkey` и состояния `ConfigurationView`). Наружу модуля они не
    // торчат: тип и так internal, а менять их по-прежнему можно только изнутри монитора.
    let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "hotkey")
    private let ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier

    /// Действующий набор. Читать можно снаружи (тест глушения проверяет, что монитор получил
    /// именно пустой набор), менять — только через `configure(bindings:)`.
    private(set) var bindings: ShortcutBindings
    private var machine = ShortcutStateMachine()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var healthCheckTimer: Timer?
    private var releaseTimer: Timer?
    var pushToTalkWatchdogTimer: Timer?
    var maxDurationSafetyTimer: Timer?
    private var hasSeenFirstEvent = false

    /// Какое действие сейчас держит запись — зеркалит приватное состояние `ShortcutStateMachine`
    /// (та его наружу не отдаёт), нужное дозору и принудительному завершению при потере тапа.
    var activeAction: ShortcutAction?

    /// Решение о съедании, принятое на нажатии, — до парного отпускания (Pitfall 3, research.md).
    var pendingSuppressions: [PressKey: ShortcutAction] = [:]

    init(bindings: ShortcutBindings = .default) {
        self.bindings = bindings
    }

    deinit {
        // Системные ресурсы переживают объект без явного снятия; `stop()` не вызвать (изолирован).
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        healthCheckTimer?.invalidate()
        releaseTimer?.invalidate()
        pushToTalkWatchdogTimer?.invalidate()
        maxDurationSafetyTimer?.invalidate()
    }

    /// Снимает установленный тап и гасит таймеры. Идемпотентен. Отдельный метод, а не только
    /// `deinit`: монитор переживает пересборку конвейера диктовки, «перестать слушать» нужно уметь.
    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            self.tap = nil
            logger.info("event tap removed")
        }
        healthCheckTimer?.invalidate()
        healthCheckTimer = nil
        stopPushToTalkWatchdog()
        hasSeenFirstEvent = false
    }

    /// Устанавливает тап и подписывает его на главный run loop.
    /// - Throws: `.accessibilityPermissionMissing` (проверяется до `tapCreate`) либо
    ///   `.tapCreationFailed`, если `tapCreate` отказал при наличии права.
    func start() throws {
        guard AXIsProcessTrusted() else {
            throw HotkeyMonitorError.accessibilityPermissionMissing
        }

        // Повторный `start()` обязан заменять тап, а не класть второй поверх первого.
        stop()

        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.otherMouseDown.rawValue)
            | (1 << CGEventType.otherMouseUp.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask), callback: eventTapCallback, userInfo: context
        ) else {
            throw HotkeyMonitorError.tapCreationFailed
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.tap = tap
        self.runLoopSource = source

        startHealthCheckTimer()
        logger.info("event tap installed: \(self.describeBindings(), privacy: .public)")
    }

    /// Проверяет живость тапа и восстанавливает его. Вызывается по таймеру и снаружи.
    func healthCheck() {
        guard let tap else { return }
        guard !CGEvent.tapIsEnabled(tap: tap) else { return }
        logger.warning("event tap found disabled by health check, re-enabling")
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Меняет назначения на лету: `ShortcutStateMachine` конфигурации не хранит (R9), поэтому
    /// смена сочетания не обрывает идущую запись — достаточно подменить `bindings`.
    func configure(bindings: ShortcutBindings) {
        self.bindings = bindings
        logger.info("shortcuts reconfigured: \(self.describeBindings(), privacy: .public)")
    }

    private func startHealthCheckTimer() {
        healthCheckTimer?.invalidate()
        healthCheckTimer = Timer.scheduledTimer(
            withTimeInterval: Self.healthCheckInterval, repeats: true
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.healthCheck()
            }
        }
    }
}

// MARK: - Логи

extension EventTapHotkeyMonitor {
    private func describeBindings() -> String {
        ShortcutAction.allCases
            .map { "\($0.rawValue)=\(bindings.bindings[$0].map(Self.describe) ?? "unset")" }
            .joined(separator: ", ")
    }

    /// Имя, вид сочетания или номер кнопки мыши — никогда сырой keycode.
    private static func describe(_ trigger: ShortcutTrigger) -> String {
        switch trigger {
        case .modifier(let keyCode):
            return HotkeyKeyCode.displayName(forKeyCode: keyCode)
        case .combination:
            return "combination"
        case .mouseButton(let number):
            return "mouse button \(number)"
        }
    }
}

// MARK: - Обработка событий

extension EventTapHotkeyMonitor {
    /// Разбирает событие тапа. Возвращает `nil`, если событие съедено.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let reason = type == .tapDisabledByTimeout ? "timeout" : "user input"
            logger.warning("event tap disabled by \(reason, privacy: .public), re-enabling")
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            forceEndActiveSession(reason: reason)
            return nil
        }

        if !hasSeenFirstEvent {
            hasSeenFirstEvent = true
            logger.info("event tap received its first event — the tap is live, not merely installed")
        }

        let userData = event.getIntegerValueField(.eventSourceUserData)
        let sourcePID = pid_t(event.getIntegerValueField(.eventSourceUnixProcessID))
        guard !HotkeyEventFilter.isOwnSyntheticEvent(
            userData: userData, sourcePID: sourcePID, ownPID: ownProcessIdentifier
        ) else {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .flagsChanged, .keyDown, .keyUp:
            return handleKeyboard(type: type, event: event)
        case .otherMouseDown, .otherMouseUp:
            return handleMouse(type: type, event: event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleKeyboard(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let rawFlags = event.flags.rawValue
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let isDown: Bool
        switch type {
        case .flagsChanged:
            isDown = HotkeyKeyCode.isPressed(keyCode: keyCode, rawFlags: rawFlags)
        case .keyDown:
            isDown = true
        default:
            isDown = false
        }

        if isDown, isAutorepeat {
            // Pitfall 10: авто-повтор не должен ни повторно стартовать машину, ни утечь в
            // активное приложение — своя клавиша съедается молча, чужая печатается как обычно.
            return pendingSuppressions[.key(keyCode)] != nil ? nil : Unmanaged.passUnretained(event)
        }
        return respondToPairedEvent(pressKey: .key(keyCode), event: event, isDown: isDown) {
            ShortcutMatchLogic.match(
                bindings: self.bindings, keyCode: keyCode, rawFlags: rawFlags, isDown: isDown, isAutorepeat: false
            )
        }
    }

    private func handleMouse(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let buttonNumber = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        let isDown = type == .otherMouseDown
        return respondToPairedEvent(pressKey: .mouseButton(buttonNumber), event: event, isDown: isDown) {
            ShortcutMatchLogic.matchMouse(bindings: self.bindings, buttonNumber: buttonNumber, isDown: isDown)
        }
    }

    /// Парная супрессия (Pitfall 3): решение принимается на `down` и хранится до парного `up`,
    /// даже если назначения успели измениться, — общая для клавиатуры и мыши бухгалтерия
    /// `pendingSuppressions`, которой пользуется и `isMouseButtonHeld()` для фазы хвата (REV-2).
    private func respondToPairedEvent(
        pressKey: PressKey, event: CGEvent, isDown: Bool, match: () -> ShortcutMatchLogic.Match?
    ) -> Unmanaged<CGEvent>? {
        if isDown {
            let matched = match()
            if let matched {
                pendingSuppressions[pressKey] = matched.action
            } else {
                pendingSuppressions.removeValue(forKey: pressKey)
            }
            guard let matched else { return Unmanaged.passUnretained(event) }
            return respond(to: matched, pressKey: pressKey, event: event)
        }
        if let pendingAction = pendingSuppressions.removeValue(forKey: pressKey) {
            return respond(
                to: ShortcutMatchLogic.Match(action: pendingAction, isPressed: false), pressKey: pressKey, event: event
            )
        }
        guard let matched = match() else { return Unmanaged.passUnretained(event) }
        return respond(to: matched, pressKey: pressKey, event: event)
    }

    private func respond(
        to match: ShortcutMatchLogic.Match, pressKey: PressKey, event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        // Запись созвона не проходит через машину состояний диктовки: у неё своя жизнь,
        // параллельная записи голоса (R13). Событие при этом поглощается — назначенное
        // сочетание не должно ещё и доезжать до приложения под курсором.
        guard match.action.belongsToDictationSession else {
            if match.isPressed { onCallRecordingToggle?() }
            return nil
        }

        let input = ShortcutInput.key(action: match.action, isPressed: match.isPressed)
        let outcome = perform(input, at: ProcessInfo.processInfo.systemUptime, pressKey: pressKey)
        return outcome.consumesEvent ? nil : Unmanaged.passUnretained(event)
    }

    /// Тап отключился — отпускание из окна отключения потеряно безвозвратно. Push to Talk и
    /// мышиный хват моделируют недостающее отпускание через `perform`, как и настоящее.
    private func forceEndActiveSession(reason: String) {
        guard let action = activeAction, action == .pushToTalk || action == .mouse else { return }
        logger.warning(
            "force-ending \(action.rawValue, privacy: .public) session, tap disabled by \(reason, privacy: .public)"
        )
        perform(.key(action: action, isPressed: false), at: ProcessInfo.processInfo.systemUptime)
    }
}

// MARK: - Машина состояний

extension EventTapHotkeyMonitor {
    /// Передаёт вход машине, синхронизирует `activeAction`; эффекты и дозор — дело `perform`.
    @discardableResult
    private func dispatch(_ input: ShortcutInput, at timestamp: TimeInterval) -> ShortcutOutcome {
        let outcome = machine.handle(input, at: timestamp)
        for effect in outcome.effects {
            switch effect {
            case .start(_, let action):
                activeAction = action
            case .end, .cancel:
                activeAction = nil
            case .scheduleReleaseCheck, .cancelReleaseCheck:
                break
            }
        }
        return outcome
    }

    /// Машина + эффекты + дозор одним вызовом — единая точка входа для всех источников.
    ///
    /// `pressKey` — клавиша/кнопка живого события, только она умеет породить эффект `.start`
    /// (тесты и оба других вызывающих — `forceEndActiveSession`/таймер дребезга — несут только
    /// `.end`/`.cancel`/`.ignored`, поэтому оставляют параметр `nil`); нужен, только если
    /// `onPressStart` откажет и придётся снять недавнюю запись из `pendingSuppressions` (REV-19).
    @discardableResult
    func perform(_ input: ShortcutInput, at timestamp: TimeInterval, pressKey: PressKey? = nil) -> ShortcutOutcome {
        let outcome = dispatch(input, at: timestamp)
        apply(outcome.effects, pressKey: pressKey)
        syncPushToTalkWatchdog()
        return outcome
    }

    /// Безусловно обрывает активную сессию — обходит `dispatch(_:at:)` и, значит, `handle`
    /// целиком: та в фазе «жду второй щелчок» намеренно ничего не делает на обычном входе,
    /// именно поэтому периодический дозор бился в неё вхолостую (REV-16). Единственный
    /// вызывающий — страховка максимальной длительности в
    /// `EventTapHotkeyMonitor+Watchdog.swift`, у которой уже нет другого пути: обычный
    /// `perform(.key(...))` через периодический дозор уже пробовался первым и схлопнулся
    /// в no-op после ложной классификации «щелчок» — вот почему потолок обязан бить мимо этого
    /// входа целиком.
    /// - Parameters:
    ///   - pressKey: клавиша/кнопка, которой была начата сессия — снимается из
    ///     `pendingSuppressions` той же бухгалтерией, что и настоящее отпускание (REV-16, п.1);
    ///     иначе следующее реальное нажатие той же кнопки застало бы в учёте призрак прежней
    ///     сессии, а `WatchdogLogic.isMouseButtonHeld` продолжал бы врать, что кнопка зажата.
    ///   - reason: причина в лог, для диагностики зависаний постфактум.
    func abortActiveSession(pressKey: PressKey, reason: String) {
        guard let outcome = machine.abortActiveSession() else { return }
        logger.warning("\(reason, privacy: .public), aborting the stuck session unconditionally")
        pendingSuppressions.removeValue(forKey: pressKey)
        activeAction = nil
        apply(outcome.effects, pressKey: pressKey)
        syncPushToTalkWatchdog()
    }

    private func apply(_ effects: [ShortcutEffect], pressKey: PressKey?) {
        for effect in effects {
            switch effect {
            case .start(_, let action):
                guard onPressStart?(action) != false else {
                    // Координатор отказал старту (REV-19, обычно — уже идёт запись/перевод):
                    // машина только что завела сессию на входе в `dispatch(_:at:)`, но
                    // координатор её так и не начал — откатываем автомат тихо, не через
                    // `abortActiveSession(pressKey:reason:)`: тот применяет эффект `.end`
                    // (страховка длительности обязана закрыть уже что-то записавшую сессию), а
                    // здесь эффекты отбрасываются целиком — координатор не то что не закончил
                    // запись, он её вовсе не открывал.
                    logger.info("hotkey press rejected by the coordinator, rolling back the phantom session")
                    _ = machine.abortActiveSession()
                    activeAction = nil
                    if let pressKey {
                        pendingSuppressions.removeValue(forKey: pressKey)
                    }
                    continue
                }
            case .end:
                onPressEnd?()
            case .cancel:
                onCancel?()
            case .scheduleReleaseCheck(let delay):
                scheduleReleaseCheck(after: delay)
            case .cancelReleaseCheck:
                releaseTimer?.invalidate()
                releaseTimer = nil
            }
        }
    }

    /// Таймер подтверждения отпускания; ранний повторный вход отбросит запоздалый `releaseSettled`.
    private func scheduleReleaseCheck(after delay: TimeInterval) {
        releaseTimer?.invalidate()
        releaseTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.releaseTimer = nil
                self.perform(.releaseSettled, at: ProcessInfo.processInfo.systemUptime)
            }
        }
    }
}

/// Ключ парной супрессии: по нему решение, принятое на нажатии, находится на отпускании.
/// Не `private`: им пользуется и дозор в `EventTapHotkeyMonitor+Watchdog.swift`. `nonisolated`,
/// как и `ShortcutAction`: чистый предикат `WatchdogLogic.isMouseButtonHeld` читает словарь
/// `[PressKey: ShortcutAction]` вне `@MainActor`, а без этой пометки его конформанс `Hashable`
/// по умолчанию изоляции проекта (`-default-isolation=MainActor`) считался бы MainActor-only —
/// значение без состояния и без побочных эффектов не должно тащить за собой изоляцию актора.
nonisolated enum PressKey: Hashable {
    case key(Int)
    case mouseButton(Int)
}

/// Коллбэк тапа. C-функция: источник в главном run loop, вызов приходит на главном потоке,
/// `assumeIsolated` констатирует факт, а не обходит проверку.
private let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<EventTapHotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
    return MainActor.assumeIsolated {
        monitor.handle(type: type, event: event)
    }
}
