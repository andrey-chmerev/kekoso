//
//  MCPDispatchLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

@Suite("MCPDispatchLogic.classify — разбор входящей строки")
struct MCPDispatchLogicTests {
    @Test("notifications/cancelled распознаётся как уведомление, а не запрос")
    func notificationsCancelledIsNotification() {
        let line = #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#
        guard case .notification(let notification) = MCPDispatchLogic.classify(line) else {
            Issue.record("Ожидалось уведомление")
            return
        }
        #expect(notification.method == "notifications/cancelled")
    }

    @Test("notifications/initialized распознаётся как уведомление, а не запрос")
    func notificationsInitializedIsNotification() {
        let line = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
        guard case .notification(let notification) = MCPDispatchLogic.classify(line) else {
            Issue.record("Ожидалось уведомление")
            return
        }
        #expect(notification.method == "notifications/initialized")
    }

    @Test("Битый JSON даёт .malformed с кодом -32700, а не бросок")
    func brokenJSONIsMalformedParseError() {
        let line = "{not valid json at all"
        guard case .malformed(let error) = MCPDispatchLogic.classify(line) else {
            Issue.record("Ожидался .malformed")
            return
        }
        #expect(error.code == MCPError.parseErrorCode)
    }

    @Test("Пустая строка молча игнорируется, а не считается мусором")
    func emptyLineIsIgnored() {
        #expect(MCPDispatchLogic.classify("") == .empty)
    }

    @Test("Строка из одних пробелов молча игнорируется, а не считается мусором")
    func whitespaceOnlyLineIsIgnored() {
        #expect(MCPDispatchLogic.classify("   \t  \n") == .empty)
    }

    @Test("Строка длиной в мегабайт разбирается целиком")
    func megabyteLineParsesInFull() throws {
        let bigString = String(repeating: "a", count: 1_000_000)
        let request = MCPRequest(id: .number(1), method: "tools/call", params: .string(bigString))
        let data = try MCPValue.encoder.encode(request)
        let line = try #require(String(bytes: data, encoding: .utf8))

        guard case .request(let decoded) = MCPDispatchLogic.classify(line) else {
            Issue.record("Ожидался запрос")
            return
        }
        #expect(decoded.params?.string?.count == 1_000_000)
    }

    @Test("Батч (массив запросов) распознаётся как батч, а не как мусор")
    func batchIsRecognizedAsBatch() {
        let line = #"""
        [
            {"jsonrpc":"2.0","id":1,"method":"tools/list"},
            {"jsonrpc":"2.0","method":"notifications/initialized"}
        ]
        """#
        guard case .batch(let elements) = MCPDispatchLogic.classify(line) else {
            Issue.record("Ожидался батч")
            return
        }
        #expect(elements.count == 2)
    }

    @Test("Запрос без id, но с обычным методом — тоже уведомление по наличию id")
    func requestWithoutIDIsNotificationRegardlessOfMethodName() {
        let line = #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"x"}}"#
        guard case .notification(let notification) = MCPDispatchLogic.classify(line) else {
            Issue.record("Ожидалось уведомление")
            return
        }
        #expect(notification.method == "tools/call")
    }
}
