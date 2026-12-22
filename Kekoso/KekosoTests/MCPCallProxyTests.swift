//
//  MCPCallProxyTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// Проксирование `tools/call` (`KekosoMCP/MCPCallProxy.swift`) живёт в таргете хелпера, который
/// `KekosoTests` не линкует (тот же приём, что у `MCPSocketClientTests`/`MCPHandshakeTests`) —
/// поэтому здесь проверяется вся её чистая часть целиком: `MCPCancellationRegistry`, который
/// решает, слать ли прогресс и финальный ответ, и переводит `MCPWireProgress` в
/// `notifications/progress`.
@Suite("MCPCancellationRegistry — прогресс и отмена tools/call")
struct MCPCallProxyTests {
    @Test("Прогресс идёт регулярно, пока вызов не отменён — часовое распознавание не упрётся в idle-таймаут (AC4)")
    func progressKeepsFlowingWhileCallIsActive() {
        var registry = MCPCancellationRegistry()
        let wireID = registry.register(externalID: "req-1", progressToken: .string("token-1"))

        let fractions: [Double] = [0.1, 0.3, 0.6, 0.9]
        for fraction in fractions {
            let notification = registry.progressNotification(requestID: wireID, fraction: fraction)
            #expect(notification?.method == "notifications/progress")
            #expect(notification?.params?["progressToken"] == .string("token-1"))
            #expect(notification?.params?["progress"]?.double == fraction)
        }
    }

    @Test("После notifications/cancelled по этому requestId не уходит больше ни одного сообщения (AC5)")
    func silenceAfterCancellation() {
        var registry = MCPCancellationRegistry()
        let wireID = registry.register(externalID: "req-2", progressToken: .string("token-2"))

        // До отмены прогресс уходит как обычно.
        #expect(registry.progressNotification(requestID: wireID, fraction: 0.2) != nil)
        #expect(registry.shouldSendResponse(requestID: wireID))

        registry.cancel(requestID: wireID)

        // После отмены — ни прогресса, ни финального ответа. Тест обязан проверять именно
        // отсутствие сообщений, а не то, что где-то отдельно выставился флаг "работа прекращена".
        #expect(registry.progressNotification(requestID: wireID, fraction: 0.4) == nil)
        #expect(registry.progressNotification(requestID: wireID, fraction: 1.0) == nil)
        #expect(!registry.shouldSendResponse(requestID: wireID))
    }

    @Test("Отмена неизвестного requestId игнорируется молча")
    func cancellingUnknownRequestIsSilentlyIgnored() {
        var registry = MCPCancellationRegistry()
        let wireID = registry.register(externalID: "req-3", progressToken: .string("token-3"))

        registry.cancel(requestID: "does-not-exist")

        // Вызов, о котором реестр никогда не знал, не задевает существующие записи — и сам
        // не должен ничего сломать (ни исключения, ни падения).
        #expect(registry.progressNotification(requestID: wireID, fraction: 0.5) != nil)
        #expect(registry.shouldSendResponse(requestID: wireID))
    }

    @Test("Прогресс не шлётся, если клиент не прислал progressToken")
    func noProgressWithoutProgressToken() {
        var registry = MCPCancellationRegistry()
        let wireID = registry.register(externalID: "req-4", progressToken: nil)

        #expect(registry.progressNotification(requestID: wireID, fraction: 0.5) == nil)
        // Финальный ответ по-прежнему уходит — отсутствие токена не значит отмену.
        #expect(registry.shouldSendResponse(requestID: wireID))
    }

    @Test("Вызов, о котором реестр не знает вовсе, не получает прогресса")
    func unregisteredCallGetsNoProgress() {
        let registry = MCPCancellationRegistry()
        #expect(registry.progressNotification(requestID: "ghost", fraction: 0.5) == nil)
    }

    @Test("После finish запись исчезает — дальнейшая отмена того же requestId не приводит к сообщениям")
    func finishRemovesTheRecord() {
        var registry = MCPCancellationRegistry()
        let wireID = registry.register(externalID: "req-5", progressToken: .string("token-5"))
        registry.finish(requestID: wireID)

        #expect(registry.progressNotification(requestID: wireID, fraction: 0.5) == nil)
    }

    // MARK: - REV-23: идентификатор провода не выводится из внешнего id клиента

    @Test("Два вызова с одинаковым внешним id из двух разных экземпляров реестра получают разные идентификаторы")
    func wireIDsDifferAcrossProxyInstancesEvenWithSameExternalID() {
        // Внешний JSON-RPC `id` выбирает каждый клиент независимо и почти всегда начинает с
        // малых последовательных чисел — два одновременно подключённых агента (Claude Code и
        // Codex рядом, каждый со своим экземпляром хелпера и своим `MCPCancellationRegistry`)
        // реалистично оба пришлют "1". Идентификатор провода не должен совпасть в ответ.
        var firstAgentRegistry = MCPCancellationRegistry()
        var secondAgentRegistry = MCPCancellationRegistry()

        let firstWireID = firstAgentRegistry.register(externalID: "1", progressToken: nil)
        let secondWireID = secondAgentRegistry.register(externalID: "1", progressToken: nil)

        #expect(firstWireID != secondWireID)
        // И ни один из них не совпадает с самим внешним id — иначе угадывание было бы тривиальным.
        #expect(firstWireID != "1")
        #expect(secondWireID != "1")
    }

    @Test("wireID(forExternalID:) находит идентификатор провода активного вызова по внешнему id")
    func wireIDLookupFindsActiveCall() {
        var registry = MCPCancellationRegistry()
        let wireID = registry.register(externalID: "req-6", progressToken: .string("token-6"))

        #expect(registry.wireID(forExternalID: "req-6") == wireID)
    }

    @Test("wireID(forExternalID:) не находит вызов, о котором реестр никогда не знал")
    func wireIDLookupReturnsNilForUnknownExternalID() {
        let registry = MCPCancellationRegistry()
        #expect(registry.wireID(forExternalID: "ghost") == nil)
    }

    @Test("После finish соответствие внешний id → провод вычищается — реестр не растёт за долгую сессию")
    func finishClearsExternalToWireMappingWithoutLeaking() {
        var registry = MCPCancellationRegistry()

        for index in 0..<50 {
            let externalID = "req-\(index)"
            let wireID = registry.register(externalID: externalID, progressToken: nil)
            registry.finish(requestID: wireID)
        }

        #expect(registry.activeCallCount == 0)
        #expect(registry.wireID(forExternalID: "req-0") == nil)
        #expect(registry.wireID(forExternalID: "req-49") == nil)
    }
}
