//
//  ClipboardPasteDeliveryTests.swift
//  KekosoTests
//

import AppKit
import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой части доставки текста: правило расписки, пригодность снимка буфера и
/// решение о его судьбе после вставки. Это ровно те места, где ошибка не падает, а тихо
/// подменяет данные пользователя, — худший класс бага для диктовки, поэтому каждая ветка
/// решения закрыта отдельным тестом. Живой `NSPasteboard`, синтетические события и раскладка
/// Dvorak проверяются вручную (plan.md, задача 19, пункт Manual).
@Suite("Вставка через буфер (ClipboardPasteLogic / PasteReceipt)")
struct ClipboardPasteDeliveryTests {
    // MARK: - Расписка

    @Test("запрос NSPasteboardTypeString засчитывается как расписка")
    func stringRequestIsAReceipt() {
        var receipt = PasteReceipt()

        let isReceipt = receipt.registerRequest(forType: NSPasteboard.PasteboardType.string.rawValue)

        #expect(isReceipt)
        #expect(receipt.isAcknowledged)
    }

    @Test("запрос служебного типа — это инспекция менеджером буфера, а не расписка")
    func markerTypeRequestIsNotAReceipt() {
        var receipt = PasteReceipt()

        let isReceipt = receipt.registerRequest(forType: "org.nspasteboard.TransientType")

        #expect(!isReceipt)
        #expect(!receipt.isAcknowledged, "иначе буфер восстановится до того, как приложение прочитает текст")
        #expect(receipt.inspectionCount == 1)
    }

    @Test("инспекции не мешают засчитать пришедшую следом настоящую расписку")
    func inspectionsDoNotBlockLaterReceipt() {
        var receipt = PasteReceipt()

        receipt.registerRequest(forType: "org.nspasteboard.TransientType")
        receipt.registerRequest(forType: NSPasteboard.PasteboardType.rtf.rawValue)
        receipt.registerRequest(forType: NSPasteboard.PasteboardType.string.rawValue)

        #expect(receipt.isAcknowledged)
        #expect(receipt.inspectionCount == 2)
    }

    @Test("расписка — только строковый тип, RTF и HTML ею не являются")
    func onlyStringTypeCounts() {
        #expect(ClipboardPasteLogic.isDeliveryReceipt(type: NSPasteboard.PasteboardType.string.rawValue))
        #expect(!ClipboardPasteLogic.isDeliveryReceipt(type: NSPasteboard.PasteboardType.rtf.rawValue))
        #expect(!ClipboardPasteLogic.isDeliveryReceipt(type: NSPasteboard.PasteboardType.html.rawValue))
    }

    // MARK: - Пригодность снимка

    @Test("снимок пригоден, если буфер не менялся во время чтения")
    func snapshotIsUsableWhenClipboardStable() {
        #expect(ClipboardPasteLogic.snapshotIsUsable(changeCountBefore: 42, changeCountAfter: 42))
    }

    @Test("снимок непригоден, если ленивый провайдер растянул чтение и буфер успел смениться")
    func snapshotIsUnusableWhenClipboardChangedMidRead() {
        #expect(!ClipboardPasteLogic.snapshotIsUsable(changeCountBefore: 42, changeCountAfter: 43))
    }

    // MARK: - Решение о судьбе буфера

    @Test("прежнее содержимое возвращается, когда после нас в буфер никто не писал")
    func restoresSnapshotWhenNobodyWroteAfterUs() {
        let action = ClipboardPasteLogic.restoreAction(
            hasSnapshot: true,
            changeCountAtOurWrite: 100,
            currentChangeCount: 100
        )

        #expect(action == .restoreSnapshot)
    }

    @Test("буфер пользователя не затирается, если он скопировал своё во время вставки")
    func leavesUserContentAlone() {
        let action = ClipboardPasteLogic.restoreAction(
            hasSnapshot: true,
            changeCountAtOurWrite: 100,
            currentChangeCount: 101
        )

        #expect(action == .leaveUntouched)
    }

    @Test("без снимка буфер очищается, а не остаётся с транскриптом внутри")
    func clearsWhenSnapshotUnavailable() {
        let action = ClipboardPasteLogic.restoreAction(
            hasSnapshot: false,
            changeCountAtOurWrite: 100,
            currentChangeCount: 100
        )

        #expect(action == .clear)
    }

    @Test("чужая запись важнее отсутствия снимка — очистка не затирает то, что положил пользователь")
    func foreignWriteWinsOverMissingSnapshot() {
        let action = ClipboardPasteLogic.restoreAction(
            hasSnapshot: false,
            changeCountAtOurWrite: 100,
            currentChangeCount: 101
        )

        #expect(action == .leaveUntouched)
    }

    // MARK: - Пригодность поля ввода

    @Test("незнакомая или недоступная роль считается пригодной — отказ вставить хуже лишней вставки")
    func unknownRoleIsAccepted() {
        #expect(ClipboardPasteLogic.acceptsText(role: nil))
        #expect(ClipboardPasteLogic.acceptsText(role: "AXWebArea"))
        #expect(ClipboardPasteLogic.acceptsText(role: "AXGroup"))
    }

    @Test("текстовые роли принимают текст")
    func textRolesAreAccepted() {
        #expect(ClipboardPasteLogic.acceptsText(role: "AXTextField"))
        #expect(ClipboardPasteLogic.acceptsText(role: "AXTextArea"))
        #expect(ClipboardPasteLogic.acceptsText(role: "AXComboBox"))
    }

    @Test("роли, которые текста заведомо не принимают, отсекаются")
    func nonTextRolesAreRejected() {
        #expect(!ClipboardPasteLogic.acceptsText(role: "AXButton"))
        #expect(!ClipboardPasteLogic.acceptsText(role: "AXCheckBox"))
        #expect(!ClipboardPasteLogic.acceptsText(role: "AXSlider"))
    }

    // MARK: - Контракт с хоткеем

    @Test("метка синтетических событий у вставки и у хоткея — одна и та же константа")
    func markerIsSharedWithHotkeyLayer() {
        #expect(HotkeyEventFilter.isOwnSyntheticEvent(
            userData: SyntheticEventMarker.value,
            sourcePID: 4242,
            ownPID: 777
        ), "иначе собственный ⌘V запустил бы новую сессию записи")
    }

    @Test("вставка посылает левый Command, а хоткей по умолчанию — правый")
    func pasteUsesTheOppositeCommandKey() {
        #expect(HotkeyKeyCode.leftCommand != HotkeyKeyCode.rightCommand)
        #expect(ShortcutBindings.default.bindings[.toggleRecording] == .modifier(keyCode: HotkeyKeyCode.rightCommand))
    }
}
