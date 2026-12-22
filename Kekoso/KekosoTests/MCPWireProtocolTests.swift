//
//  MCPWireProtocolTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

@Suite("Провод между хелпером и приложением — версия и кадрирование")
struct MCPWireProtocolTests {
    private let clientInfo = MCPClientInfo(name: "claude-code", version: "1.0")

    // MARK: - Версия провода

    @Test("Совпадающие версии проходят проверку без ошибки")
    func matchingVersionsValidate() throws {
        try MCPWireVersionLogic.validate(requestVersion: 1, knownVersion: 1)
    }

    @Test("Разошедшиеся версии дают типизированную ошибку версии провода")
    func mismatchedVersionsThrowTypedError() {
        #expect(throws: MCPWireError.versionMismatch(helper: 2, app: 1)) {
            try MCPWireVersionLogic.validate(requestVersion: 2, knownVersion: 1)
        }
    }

    @Test("Текст ошибки версии прямо велит перезапустить MCP-сервер, называя обе версии")
    func versionMismatchMessageTellsUserToRestart() {
        let message = MCPWireError.versionMismatch(helper: 2, app: 1).errorDescription ?? ""
        #expect(message.localizedCaseInsensitiveContains("restart"))
        #expect(message.contains("2"))
        #expect(message.contains("1"))
    }

    // MARK: - Кадрирование: круговой прогон

    @Test("Запрос с расшифровкой в мегабайт переживает круговой прогон целиком")
    func megabyteBodyRoundTrips() throws {
        let bigTranscript = String(repeating: "строка расшифровки со своим переводом строки\n", count: 30_000)
        #expect(bigTranscript.utf8.count > 1_000_000)

        let request = MCPWireRequest(
            clientInfo: clientInfo,
            tool: "transcribe.get",
            arguments: ["text": .string(bigTranscript)],
            requestID: "req-1"
        )

        let payload = try MCPValue.encoder.encode(request)
        let frame = MCPWireFraming.encode(payload)

        let extracted = try #require(try MCPWireFraming.extractFrame(from: frame))
        #expect(extracted.remainder.isEmpty)

        let decodedRequest = try MCPValue.decoder.decode(MCPWireRequest.self, from: extracted.payload)
        #expect(decodedRequest == request)
    }

    // MARK: - Кадрирование: неполный кадр

    @Test("Неполный кадр не разбирается как валидный и не теряет остаток")
    func incompleteFrameIsNotParsed() throws {
        let request = MCPWireRequest(
            clientInfo: clientInfo,
            tool: "transcribe.get",
            arguments: ["text": "короткий текст"],
            requestID: "req-2"
        )
        let payload = try MCPValue.encoder.encode(request)
        let frame = MCPWireFraming.encode(payload)

        // Половина кадра — включая случай, где не хватает данных даже на сам заголовок.
        let half = Data(frame.prefix(frame.count / 2))
        #expect(try MCPWireFraming.extractFrame(from: half) == nil)

        let onlyHeader = Data(frame.prefix(2))
        #expect(try MCPWireFraming.extractFrame(from: onlyHeader) == nil)

        // Дописываем остаток тем же буфером целиком — вызывающий обязан был его сохранить,
        // и полный буфер обязан дать ровно исходное тело, без потерь на границе.
        let complete = try #require(try MCPWireFraming.extractFrame(from: frame))
        #expect(complete.payload == payload)
        #expect(complete.remainder.isEmpty)
    }

    @Test("Два кадра, пришедшие одним чтением сокета, разбираются оба по очереди")
    func multipleFramesInOneReadAreExtractedInOrder() throws {
        let first = try MCPValue.encoder.encode(
            MCPWireRequest(clientInfo: clientInfo, tool: "a", arguments: "1", requestID: "1")
        )
        let second = try MCPValue.encoder.encode(
            MCPWireRequest(clientInfo: clientInfo, tool: "b", arguments: "2", requestID: "2")
        )
        var combined = MCPWireFraming.encode(first)
        combined.append(MCPWireFraming.encode(second))

        let firstExtract = try #require(try MCPWireFraming.extractFrame(from: combined))
        #expect(firstExtract.payload == first)

        let secondExtract = try #require(try MCPWireFraming.extractFrame(from: firstExtract.remainder))
        #expect(secondExtract.payload == second)
        #expect(secondExtract.remainder.isEmpty)
    }

    // MARK: - Кадрирование: потолок длины

    @Test("Кадр с длиной больше потолка отвергается по одному заголовку, не выделяя память под тело")
    func oversizedFrameIsRejectedWithoutAllocatingBody() {
        let declaredLength = UInt32(MCPWireFraming.maxFrameLength + 1)
        // Тело не досылаем вовсе: если бы реализация ждала все объявленные байты перед
        // проверкой потолка, этот вызов должен был бы либо зависнуть, либо выделить память,
        // которой в буфере физически нет.
        let header = Data([
            UInt8((declaredLength >> 24) & 0xFF),
            UInt8((declaredLength >> 16) & 0xFF),
            UInt8((declaredLength >> 8) & 0xFF),
            UInt8(declaredLength & 0xFF)
        ])

        let limit = MCPWireFraming.maxFrameLength
        let expectedError = MCPWireError.frameTooLarge(declared: Int(declaredLength), limit: limit)
        #expect(throws: expectedError) {
            try MCPWireFraming.extractFrame(from: header)
        }
    }

    // MARK: - Ответ и прогресс

    @Test("Ответ с ошибкой рассинхрона версий переживает круговой прогон")
    func wireResponseWithVersionMismatchRoundTrips() throws {
        let response = MCPWireResponse.failure(requestID: "req-3", .versionMismatch(helper: 2, app: 1))
        let data = try MCPValue.encoder.encode(response)
        let decoded = try MCPValue.decoder.decode(MCPWireResponse.self, from: data)
        #expect(decoded == response)
    }

    @Test("Ответ с результатом переживает круговой прогон и не несёт error")
    func wireResponseWithResultRoundTrips() throws {
        let response = MCPWireResponse.result(requestID: "req-4", ["text": "готово"])
        let data = try MCPValue.encoder.encode(response)
        let decoded = try MCPValue.decoder.decode(MCPWireResponse.self, from: data)
        #expect(decoded == response)
    }

    @Test("Кадр прогресса переживает круговой прогон")
    func progressRoundTrips() throws {
        let progress = MCPWireProgress(requestID: "req-5", fraction: 0.42, message: "распознаю...")
        let data = try MCPValue.encoder.encode(progress)
        let decoded = try MCPValue.decoder.decode(MCPWireProgress.self, from: data)
        #expect(decoded == progress)
    }
}
