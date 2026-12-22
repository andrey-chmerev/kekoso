//
//  ClipboardPasteDelivery.swift
//  Kekoso
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

/// Доставка текста через буфер обмена и синтетический ⌘V.
///
/// Порядок шагов и причины, по которым он именно такой:
///
/// 1. **Право на отправку событий** проверяется через `CGPreflightPostEventAccess()`, а не
///    через `AXIsProcessTrusted()`. Это разные записи TCC: Accessibility может быть выдан,
///    а отправка событий — нет, и тогда `CGEvent.post` тихо не делает ничего.
/// 2. **Снимок прежнего содержимого** снимается со сверкой `changeCount` до и после: ленивый
///    data provider чужого приложения способен растянуть чтение так, что буфер за это время
///    сменится, и снимок будет описывать уже не то, что там лежит.
/// 3. **Текст публикуется отложенным обещанием** — `declareTypes(_:owner:)` без немедленной
///    записи. Расписку даёт запрос `NSPasteboardTypeString` в `pasteboard(_:provideDataForType:)`:
///    это и есть момент, когда целевое приложение действительно читает текст.
/// 4. **⌘V отправляется полной последовательностью клавиш** Command↓ V↓ V↑ Command↑, а не
///    одной клавишей V с флагом `.maskCommand`: после засыпания и пробуждения состояние
///    модификаторов сессии бывает недостоверным, и flag-only комбинация не срабатывает.
///    Keycode для V резолвится через `UCKeyTranslate` — хардкод `0x09` ломается на Dvorak.
/// 5. **Буфер восстанавливается по расписке**, а не по фиксированной задержке. Задержка
///    проигрывает гонку под нагрузкой, и пользователю вставляется прежнее содержимое буфера
///    вместо его слов — у Handy это открытый баг. Если пользователь за это время скопировал
///    своё, его содержимое не затирается; если снимок снять не удалось, буфер очищается —
///    транскрипт там не остаётся ни при каком исходе.
///
/// Secure Input этот слой не проверяет: он не про буфер, а про то, доходят ли события до
/// приложения вообще, и решение принимается выше — конвейером, до вызова `deliver`.
/// `DeliveryFailure.secureInputActive` существует именно для этого исхода.
@MainActor
final class ClipboardPasteDelivery: NSObject, TextDelivery {
    private let pasteboard: NSPasteboard
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "delivery")

    /// Шаг опроса расписки. Опрос, а не продолжение с возобновлением из ObjC-коллбэка:
    /// коллбэк буфера приходит извне нашего кода и может не прийти вовсе, а гонка между
    /// «расписка пришла» и «истёк таймаут» на континуации стоила бы двойного resume — то
    /// есть падения. Шаг в 20 мс на восьмисекундном окне ничего не стоит.
    private static let receiptPollInterval: TimeInterval = 0.02

    private var receipt = PasteReceipt()
    private var promisedText: String?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        super.init()
    }

    /// Доставляет текст в активное поле ввода. Ошибку не бросает: текст к этому моменту уже
    /// лежит в истории, поэтому любой исход — это `DeliveryOutcome`.
    func deliver(_ text: String, to target: NSRunningApplication?) async -> DeliveryOutcome {
        guard CGPreflightPostEventAccess() else {
            logger.error("post event access denied — synthetic paste would be a silent no-op")
            return .notDelivered(reason: .postEventAccessDenied)
        }

        guard ClipboardPasteLogic.acceptsText(role: focusedElementRole(of: target)) else {
            return .notDelivered(reason: .noFocusedTextField)
        }

        let snapshot = takeSnapshot()
        if snapshot == nil {
            logger.warning("clipboard snapshot unavailable — the clipboard will be cleared instead of restored")
        }

        receipt = PasteReceipt()
        promisedText = text
        let changeCountAtOurWrite = pasteboard.declareTypes([.string], owner: self)

        postCommandV()

        let acknowledged = await waitForReceipt()
        if acknowledged {
            // Пауза после расписки: приложения нередко читают буфер не один раз, и
            // мгновенное восстановление проиграло бы второму чтению.
            try? await Task.sleep(nanoseconds: UInt64(ClipboardPasteLogic.quietPeriod * 1_000_000_000))
        }

        applyRestore(snapshot: snapshot, changeCountAtOurWrite: changeCountAtOurWrite)
        promisedText = nil

        return acknowledged ? .pasted : .notDelivered(reason: .pasteNotAcknowledged)
    }

    // MARK: - Расписка

    /// Коллбэк владельца буфера: целевое приложение запросило данные обещанного типа.
    /// Единственное место, где транскрипт реально попадает в буфер обмена.
    /// Объявлен `@objc` без `override`: владелец буфера — неформальный протокол из
    /// `NSPasteboard.h`, объявления в `NSObject` у него нет, и AppKit находит метод по
    /// селектору. Отсюда же требование наследоваться от `NSObject`.
    @objc(pasteboard:provideDataForType:)
    func pasteboard(_ sender: NSPasteboard, provideDataForType type: NSPasteboard.PasteboardType) {
        let isReceipt = receipt.registerRequest(forType: type.rawValue)
        guard isReceipt, let promisedText else { return }
        sender.setString(promisedText, forType: type)
    }

    /// Ждёт расписку до `restoreTimeout`. Возвращает `false`, если она не пришла.
    private func waitForReceipt() async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + ClipboardPasteLogic.restoreTimeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if receipt.isAcknowledged { return true }
            try? await Task.sleep(nanoseconds: UInt64(Self.receiptPollInterval * 1_000_000_000))
        }
        logger.warning("paste was not acknowledged within the timeout — the target application never read the text")
        return false
    }

    // MARK: - Снимок и восстановление буфера

    /// Снимает содержимое буфера со сверкой `changeCount` до и после чтения.
    /// `nil` означает, что система отказала в чтении, — тогда буфер будет очищен, а не
    /// восстановлен (R20a, AC21c).
    private func takeSnapshot() -> [[NSPasteboard.PasteboardType: Data]]? {
        let changeCountBefore = pasteboard.changeCount
        guard let items = pasteboard.pasteboardItems else { return nil }

        var snapshot: [[NSPasteboard.PasteboardType: Data]] = []
        for item in items {
            var payload: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    payload[type] = data
                }
            }
            // Элемент объявил типы, но не отдал ни байта — это и есть отказ в чтении.
            guard !item.types.isEmpty, !payload.isEmpty else { return nil }
            snapshot.append(payload)
        }

        guard ClipboardPasteLogic.snapshotIsUsable(
            changeCountBefore: changeCountBefore,
            changeCountAfter: pasteboard.changeCount
        ) else {
            return nil
        }
        return snapshot
    }

    private func applyRestore(
        snapshot: [[NSPasteboard.PasteboardType: Data]]?,
        changeCountAtOurWrite: Int
    ) {
        let action = ClipboardPasteLogic.restoreAction(
            hasSnapshot: snapshot != nil,
            changeCountAtOurWrite: changeCountAtOurWrite,
            currentChangeCount: pasteboard.changeCount
        )

        switch action {
        case .leaveUntouched:
            logger.info("clipboard changed during paste — leaving the user's own content alone")
        case .clear:
            pasteboard.clearContents()
        case .restoreSnapshot:
            pasteboard.clearContents()
            guard let snapshot, !snapshot.isEmpty else { return }
            let items = snapshot.map { payload -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in payload {
                    item.setData(data, forType: type)
                }
                return item
            }
            pasteboard.writeObjects(items)
        }
    }

    // MARK: - Синтетический ⌘V

    /// Отправляет ⌘V полной последовательностью клавиш, помечая каждое событие маркером,
    /// по которому собственный `CGEventTap` их отбрасывает (R23, AC24).
    ///
    /// Модификатор посылается настоящими событиями клавиши, а не только флагом
    /// `.maskCommand`: после засыпания и пробуждения состояние модификаторов сессии бывает
    /// недостоверным, и flag-only комбинация до приложения не доходит.
    ///
    /// Клавиша Command берётся **левая** (`0x37`), тогда как хоткей по умолчанию — правая
    /// (`0x36`). Это вторая, структурная линия защиты от самоперехвата; основной остаётся
    /// метка, потому что R10 разрешает назначить хоткеем и левый ⌘.
    private func postCommandV() {
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            logger.error("failed to create an event source for the synthetic paste")
            return
        }
        let keyCodeV = Self.resolveKeyCodeForV()
        let commandKeyCode = CGKeyCode(HotkeyKeyCode.leftCommand)

        let events = [
            CGEvent(keyboardEventSource: source, virtualKey: commandKeyCode, keyDown: true),
            CGEvent(keyboardEventSource: source, virtualKey: keyCodeV, keyDown: true),
            CGEvent(keyboardEventSource: source, virtualKey: keyCodeV, keyDown: false),
            CGEvent(keyboardEventSource: source, virtualKey: commandKeyCode, keyDown: false)
        ]

        for (index, event) in events.enumerated() {
            guard let event else { continue }
            // Command удерживается на протяжении всей последовательности, кроме собственного
            // отпускания в конце.
            if index < 3 {
                event.flags = [.maskCommand]
            }
            event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.value)
            event.post(tap: .cghidEventTap)
        }
    }

    /// Находит keycode клавиши, печатающей «v» в текущей раскладке.
    ///
    /// Хардкод `0x09` верен только для ANSI: на Dvorak эта позиция печатает другую букву, и
    /// вставка ломается (AC23). При недоступной раскладке деградирует в ANSI-значение —
    /// это хуже, чем резолв, но лучше, чем отказ от вставки.
    private static func resolveKeyCodeForV() -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return ClipboardPasteLogic.ansiKeyCodeV
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data

        var resolved = ClipboardPasteLogic.ansiKeyCodeV
        layoutData.withUnsafeBytes { rawBuffer in
            guard let layout = rawBuffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            let keyboardType = UInt32(LMGetKbdType())

            for keyCode in UInt16(0)..<UInt16(128) {
                var deadKeyState: UInt32 = 0
                var characters = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(
                    layout,
                    keyCode,
                    UInt16(kUCKeyActionDown),
                    0,
                    keyboardType,
                    UInt32(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState,
                    characters.count,
                    &length,
                    &characters
                )
                if status == noErr, length == 1, characters[0] == UniChar(UInt8(ascii: "v")) {
                    resolved = CGKeyCode(keyCode)
                    return
                }
            }
        }
        return resolved
    }

    // MARK: - Фокус

    /// AX-роль элемента, в котором стоит курсор, или `nil`, если определить не удалось.
    /// `nil` трактуется как «пригоден»: см. `ClipboardPasteLogic.acceptsText(role:)`.
    private func focusedElementRole(of target: NSRunningApplication?) -> String? {
        let root: AXUIElement
        if let target {
            root = AXUIElementCreateApplication(target.processIdentifier)
        } else {
            root = AXUIElementCreateSystemWide()
        }

        // Значение читается сразу в `AXUIElement?` через перепривязку памяти: приведение
        // `CFTypeRef` к `AXUIElement` условным `as?` компилятор справедливо считает
        // бессмысленным (оно всегда успешно), а `as!` в проекте запрещён линтером.
        var focusedElement: AXUIElement?
        let focusStatus = withUnsafeMutablePointer(to: &focusedElement) { pointer in
            pointer.withMemoryRebound(to: CFTypeRef?.self, capacity: 1) { rebound in
                AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, rebound)
            }
        }
        guard focusStatus == .success, let focusedElement else { return nil }

        var roleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedElement, kAXRoleAttribute as CFString, &roleValue) == .success else {
            return nil
        }
        return roleValue as? String
    }
}
