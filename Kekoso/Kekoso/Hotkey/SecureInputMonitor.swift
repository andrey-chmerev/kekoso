//
//  SecureInputMonitor.swift
//  Kekoso
//

import AppKit
import Carbon
import Foundation
import IOKit
import os

/// Что именно ломает активный Secure Input — и потому что именно нужно объяснить.
///
/// Ключевое, что легко перепутать: Secure Input ломает **не вставку, а приём клавиш**.
/// Пока он включён, event tap перестаёт получать `keyDown`/`keyUp`, а `flagsChanged`
/// продолжают доходить. То есть наш модификаторный push-to-talk переживает Secure Input,
/// а отмена по Esc — нет, и комбинация с буквой умерла бы совсем молча.
enum SecureInputState: Equatable {
    /// Secure Input выключен, всё работает как обычно.
    case inactive

    /// Secure Input устойчиво включён. `blamedProcess` — имя удерживающего процесса, если
    /// его удалось определить.
    case active(blamedProcess: String?)
}

/// Отслеживание Secure Input и объяснение вместо молчаливого отказа хоткея (R22, AC22).
///
/// Порог устойчивости обязателен: Secure Input включается на доли секунды каждый раз, когда
/// фокус попадает в поле пароля, и без порога пользователь получал бы уведомление при каждом
/// вводе пароля — то есть шум вместо объяснения. Состояние считается настоящим, только если
/// продержалось `stabilityThreshold`.
@MainActor
final class SecureInputMonitor {
    /// Интервал опроса.
    static let pollInterval: TimeInterval = 1

    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "secure-input")
    private var tracker = SecureInputStabilityTracker()
    private var timer: Timer?

    /// Вызывается при устойчивой смене состояния — не на каждый опрос.
    var onStateChange: ((SecureInputState) -> Void)?

    /// Текущее устойчивое состояние.
    var state: SecureInputState { tracker.state }

    deinit {
        timer?.invalidate()
    }

    /// Начинает периодический опрос.
    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.poll()
            }
        }
        poll()
    }

    /// Останавливает опрос.
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Делает один замер. Публичный, чтобы конвейер мог опросить состояние немедленно
    /// в момент нажатия хоткея, не дожидаясь следующего тика таймера.
    func poll() {
        let isEnabled = Self.isSecureInputEnabled()
        let blamed = isEnabled ? Self.blamedProcessName() : nil

        guard let newState = tracker.observe(
            enabled: isEnabled,
            blamedProcess: blamed,
            at: ProcessInfo.processInfo.systemUptime
        ) else {
            return
        }

        switch newState {
        case .inactive:
            logger.info("secure input released")
        case .active(let process):
            logger.info("secure input held by \(process ?? "an unidentified process", privacy: .public)")
        }
        onStateChange?(newState)
    }

    /// Включён ли Secure Input прямо сейчас.
    ///
    /// **Поправка к плану**: план предполагал, что в SDK macOS 26.1 у функции нет публичного
    /// объявления и её придётся резолвить через `dlsym`. Проверено — `IsSecureEventInputEnabled()`
    /// доступна напрямую через `import Carbon` и компилируется без обходных путей.
    static func isSecureInputEnabled() -> Bool {
        IsSecureEventInputEnabled()
    }

    /// Имя процесса, удерживающего Secure Input, или `nil`.
    ///
    /// PID лежит в свойстве `IOConsoleUsers` под ключом `kCGSSessionSecureInputPID` —
    /// публичного API для этого нет, поэтому реестр читается напрямую. Свойство висит не на
    /// `IOHIDSystem`, как можно предположить, а находится рекурсивным поиском от корня
    /// реестра — проверено на этой машине: у `IOService:/IOResources/IOHIDSystem` такого
    /// ключа нет вовсе, и путь к нему молча возвращал бы `nil` всегда. Отсутствие ответа —
    /// нормальный исход: объяснение без имени виновника всё равно лучше молчания. Сам ключ
    /// появляется в словаре только пока Secure Input удерживается.
    static func blamedProcessName() -> String? {
        guard let pid = blamedProcessIdentifier() else { return nil }
        if let application = NSRunningApplication(processIdentifier: pid), let name = application.localizedName {
            return name
        }
        var nameBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_name(pid, &nameBuffer, UInt32(nameBuffer.count)) > 0 else { return nil }
        let name = String(cString: nameBuffer)
        return name.isEmpty ? nil : name
    }

    private static func blamedProcessIdentifier() -> pid_t? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != MACH_PORT_NULL else { return nil }
        defer { IOObjectRelease(root) }

        let property = IORegistryEntrySearchCFProperty(
            root,
            kIOServicePlane,
            "IOConsoleUsers" as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively)
        )
        guard let consoleUsers = property as? [[String: Any]] else { return nil }

        for user in consoleUsers {
            if let pid = user["kCGSSessionSecureInputPID"] as? NSNumber {
                return pid.int32Value
            }
        }
        return nil
    }
}

/// Порог устойчивости состояния Secure Input.
///
/// Вынесен в отдельный тип, потому что это единственная нетривиальная часть слоя: она
/// решает, отличать ли «пользователь на секунду ввёл пароль» от «Secure Input завис» —
/// а зависший `loginwindow` после блокировки экрана как раз и есть типовой случай.
nonisolated struct SecureInputStabilityTracker {
    /// Сколько состояние должно продержаться, чтобы считаться настоящим.
    static let stabilityThreshold: TimeInterval = 3

    /// Текущее устойчивое состояние.
    private(set) var state: SecureInputState = .inactive

    private var candidateSince: TimeInterval?
    private var candidateBlamedProcess: String?

    /// Регистрирует один замер. Возвращает новое состояние, если оно устойчиво сменилось,
    /// и `nil`, если менять нечего.
    mutating func observe(enabled: Bool, blamedProcess: String?, at timestamp: TimeInterval) -> SecureInputState? {
        let isCurrentlyActive: Bool
        if case .active = state {
            isCurrentlyActive = true
        } else {
            isCurrentlyActive = false
        }

        guard enabled != isCurrentlyActive else {
            candidateSince = nil
            candidateBlamedProcess = nil
            return nil
        }

        guard let since = candidateSince else {
            candidateSince = timestamp
            candidateBlamedProcess = blamedProcess
            return nil
        }

        // Имя виновника обновляем на каждом замере: за время выдержки процесс мог смениться.
        if blamedProcess != nil {
            candidateBlamedProcess = blamedProcess
        }

        guard timestamp - since >= Self.stabilityThreshold else { return nil }

        state = enabled ? .active(blamedProcess: candidateBlamedProcess) : .inactive
        candidateSince = nil
        candidateBlamedProcess = nil
        return state
    }
}

/// Тексты объяснений. Строки интерфейса в приложении только английские.
nonisolated enum SecureInputExplanation {
    /// Объяснение для пользователя. `nil`, если объяснять нечего.
    ///
    /// - Parameter shortcutsSurviveSecureInput: переживают ли текущие назначения Secure Input
    ///   (`ShortcutBindings.survivesSecureInput`). От этого зависит не формулировка, а суть:
    ///   набор без комбинаций с обычной клавишей Secure Input переживает, любой другой — нет.
    static func text(for state: SecureInputState, shortcutsSurviveSecureInput: Bool) -> String? {
        guard case .active(let blamedProcess) = state else { return nil }

        let culprit = blamedProcess.map { "“\($0)” is holding it." } ?? Localized.text("An app is holding it.")
        if shortcutsSurviveSecureInput {
            return """
            Secure Input is on, so macOS is hiding keystrokes from other apps. \(culprit) \
            Dictation still starts from your modifier shortcut, but Esc will not cancel a recording \
            and text may not paste into password fields.
            """
        }
        return """
        Secure Input is on, so macOS is hiding keystrokes from other apps, and your dictation \
        shortcut cannot fire. \(culprit) Quit or switch away from it, or set a single modifier key \
        as your shortcut — modifier keys keep working while Secure Input is on.
        """
    }
}
