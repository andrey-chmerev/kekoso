//
//  MCPMessageTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

@Suite("Модели JSON-RPC 2.0 — сообщение, ответ, ошибка")
struct MCPMessageTests {
    private func encodedString<T: Encodable>(_ value: T) throws -> String {
        String(bytes: try MCPValue.encoder.encode(value), encoding: .utf8) ?? ""
    }

    // MARK: - MCPRequestID

    @Test("Идентификатор-строка переживает круговой прогон, не становясь числом")
    func stringIDRoundTrip() throws {
        let request = MCPRequest(id: .string("abc-123"), method: "tools/list")
        let data = try MCPValue.encoder.encode(request)
        let decoded = try MCPValue.decoder.decode(MCPRequest.self, from: data)
        #expect(decoded.id == .string("abc-123"))
    }

    @Test("Идентификатор-число переживает круговой прогон, не становясь строкой")
    func numberIDRoundTrip() throws {
        let request = MCPRequest(id: .number(42), method: "tools/call")
        let data = try MCPValue.encoder.encode(request)
        let decoded = try MCPValue.decoder.decode(MCPRequest.self, from: data)
        #expect(decoded.id == .number(42))
    }

    @Test("Числовой идентификатор на проводе не в кавычках — не совпадает со строковым видом")
    func numericIDIsNotQuotedOnWire() throws {
        let json = try encodedString(MCPRequest(id: .number(7), method: "ping"))
        #expect(json.contains("\"id\":7"))
        #expect(!json.contains("\"id\":\"7\""))
    }

    // MARK: - MCPResponse: исключительность result/error

    @Test("Ответ с результатом кодирует только result, без error")
    func responseWithResultOmitsError() throws {
        let json = try encodedString(MCPResponse.result(id: .number(1), .string("ok")))
        #expect(json.contains("\"result\""))
        #expect(!json.contains("\"error\""))
    }

    @Test("Ответ с ошибкой кодирует только error, без result")
    func responseWithErrorOmitsResult() throws {
        let json = try encodedString(MCPResponse.failure(id: .string("x"), .methodNotFound()))
        #expect(json.contains("\"error\""))
        #expect(!json.contains("\"result\""))
    }

    @Test("Ответ переживает круговой прогон и для result, и для error")
    func responseRoundTrip() throws {
        let resultResponse = MCPResponse.result(id: .number(1), ["ok": true])
        let decodedResult = try MCPValue.decoder.decode(
            MCPResponse.self,
            from: MCPValue.encoder.encode(resultResponse)
        )
        #expect(decodedResult == resultResponse)

        let errorResponse = MCPResponse.failure(id: .number(2), .invalidParams("bad"))
        let decodedError = try MCPValue.decoder.decode(
            MCPResponse.self,
            from: MCPValue.encoder.encode(errorResponse)
        )
        #expect(decodedError == errorResponse)
    }

    @Test("Ответ с result: null на проводе декодируется как результат, а не как отсутствие поля")
    func responseWithExplicitNullResultDecodesAsResult() throws {
        let json = #"{"jsonrpc":"2.0","id":1,"result":null}"#
        let decoded = try MCPValue.decoder.decode(MCPResponse.self, from: Data(json.utf8))
        #expect(decoded.outcome == .result(.null))
    }

    @Test("Ответ, где на проводе присутствуют и result, и error, — испорченное сообщение")
    func responseWithBothFieldsFailsToDecode() throws {
        let json = """
        {"jsonrpc":"2.0","id":1,"result":"ok","error":{"code":-32603,"message":"internal"}}
        """
        #expect(throws: DecodingError.self) {
            _ = try MCPValue.decoder.decode(MCPResponse.self, from: Data(json.utf8))
        }
    }

    @Test("Ответ без result и без error — тоже испорченное сообщение")
    func responseWithNeitherFieldFailsToDecode() throws {
        let json = #"{"jsonrpc":"2.0","id":1}"#
        #expect(throws: DecodingError.self) {
            _ = try MCPValue.decoder.decode(MCPResponse.self, from: Data(json.utf8))
        }
    }

    // MARK: - MCPNotification: id не кодируется вовсе

    @Test("Уведомление не несёт поля id вовсе — не id: null, а отсутствие поля")
    func notificationOmitsIDField() throws {
        let json = try encodedString(MCPNotification(method: "notifications/initialized"))
        #expect(!json.contains("\"id\""))
    }

    @Test("Уведомление переживает круговой прогон")
    func notificationRoundTrip() throws {
        let notification = MCPNotification(method: "notifications/progress", params: ["value": 5])
        let decoded = try MCPValue.decoder.decode(
            MCPNotification.self,
            from: MCPValue.encoder.encode(notification)
        )
        #expect(decoded == notification)
    }

    // MARK: - MCPError: стандартные коды

    @Test("Стандартные коды ошибок JSON-RPC совпадают со спецификацией")
    func standardErrorCodes() {
        #expect(MCPError.parseError().code == -32700)
        #expect(MCPError.invalidRequest().code == -32600)
        #expect(MCPError.methodNotFound().code == -32601)
        #expect(MCPError.invalidParams().code == -32602)
        #expect(MCPError.internalError().code == -32603)
    }
}
