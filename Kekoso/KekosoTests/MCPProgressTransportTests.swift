//
//  MCPProgressTransportTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Darwin
import Foundation
import KekosoMCPKit

/// Транспорт прогресса по сокету (R7, AC4) — доводит `MCPWireOutboundFrame` от обработчика,
/// зовущего колбэк прогресса мидфлайт, до сырого клиентского чтения сокета, тем же приёмом,
/// каким `MCPSocketClient.readResponse(from:progress:)` будет разбирать этот же поток кадров
/// у настоящего хелпера. `MCPSocketClient` сам живёт в таргете `kekoso-mcp`, который
/// `KekosoTests` не линкует (см. doc-комментарий `MCPSocketClientTests`), поэтому здесь —
/// живой `MCPSocketServer` этого таргета плюс копия его алгоритма чтения на голом сокете,
/// ровно тот же приём, каким уже устроены `MCPSocketServerTests`/`MCPSocketClientTests`.
@Suite("Транспорт прогресса по сокету — конверт кадров, порядок, изоляция соединений")
struct MCPProgressTransportTests {
    private let clientInfo = MCPClientInfo(name: "test-client", version: "1.0")

    // MARK: - Прогресс мидфлайт не ломает разбор ответа

    @Test("Кадр прогресса, отправленный обработчиком по ходу работы, доезжает и не ломает разбор ответа")
    func progressFrameArrivesWithoutBreakingResponseParsing() throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = MCPSocketServer(socketDirectoryURL: directory) { request, progress, _ in
            progress(MCPWireProgress(requestID: request.requestID, fraction: 0.5, message: "halfway"))
            return .result(requestID: request.requestID, .string("done:\(request.tool)"))
        }
        try server.start()
        defer { server.stop() }

        let descriptor = try Self.connect(to: server.socketPath)
        defer { close(descriptor) }

        let request = MCPWireRequest(clientInfo: clientInfo, tool: "transcribe", arguments: .null, requestID: "req-1")
        try Self.writeRequest(request, to: descriptor)

        let outcome = try Self.readOutboundStream(from: descriptor)
        #expect(outcome.progress == [MCPWireProgress(requestID: "req-1", fraction: 0.5, message: "halfway")])
        #expect(outcome.response == .result(requestID: "req-1", .string("done:transcribe")))
    }

    // MARK: - Несколько кадров прогресса подряд

    @Test("Несколько кадров прогресса подряд доезжают все и в порядке отправки")
    func multipleProgressFramesArriveInOrder() throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let fractions: [Double] = [0.1, 0.4, 0.7, 0.95]
        let server = MCPSocketServer(socketDirectoryURL: directory) { request, progress, _ in
            for fraction in fractions {
                progress(MCPWireProgress(requestID: request.requestID, fraction: fraction))
            }
            return .result(requestID: request.requestID, .null)
        }
        try server.start()
        defer { server.stop() }

        let descriptor = try Self.connect(to: server.socketPath)
        defer { close(descriptor) }

        let request = MCPWireRequest(clientInfo: clientInfo, tool: "ping", arguments: .null, requestID: "req-2")
        try Self.writeRequest(request, to: descriptor)

        let outcome = try Self.readOutboundStream(from: descriptor)
        #expect(outcome.progress.map(\.fraction) == fractions)
        #expect(outcome.response == .result(requestID: "req-2", .null))
    }

    // MARK: - Чтение прекращается на финальном ответе

    @Test("После финального ответа граница кадра соблюдена — следующий обмен на том же соединении не задет")
    func readingStopsExactlyAtResponseBoundary() throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = MCPSocketServer(socketDirectoryURL: directory) { request, progress, _ in
            progress(MCPWireProgress(requestID: request.requestID, fraction: 0.3))
            return .result(requestID: request.requestID, .string("first:\(request.tool)"))
        }
        try server.start()
        defer { server.stop() }

        let descriptor = try Self.connect(to: server.socketPath)
        defer { close(descriptor) }

        let firstRequest = MCPWireRequest(clientInfo: clientInfo, tool: "a", arguments: .null, requestID: "req-3a")
        try Self.writeRequest(firstRequest, to: descriptor)
        let firstOutcome = try Self.readOutboundStream(from: descriptor)
        #expect(firstOutcome.progress.count == 1)
        #expect(firstOutcome.response == .result(requestID: "req-3a", .string("first:a")))

        // Если бы чтение первого ответа поглотило хоть один лишний байт из потока (или не
        // дочитало кадр целиком), второй обмен на том же соединении развалился бы здесь —
        // граница между кадрами проверяется наблюдаемым состоянием, а не таймером.
        let secondRequest = MCPWireRequest(clientInfo: clientInfo, tool: "b", arguments: .null, requestID: "req-3b")
        try Self.writeRequest(secondRequest, to: descriptor)
        let secondOutcome = try Self.readOutboundStream(from: descriptor)
        #expect(secondOutcome.progress.count == 1)
        #expect(secondOutcome.response == .result(requestID: "req-3b", .string("first:b")))
    }

    // MARK: - Несколько соединений сразу — прогресс не смешивается

    @Test("Прогресс от разных одновременных соединений не смешивается")
    func concurrentConnectionsDoNotMixProgress() throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = MCPSocketServer(socketDirectoryURL: directory) { request, progress, _ in
            progress(MCPWireProgress(requestID: request.requestID, fraction: 0.5, message: "from:\(request.tool)"))
            return .result(requestID: request.requestID, .string("echo:\(request.tool)"))
        }
        try server.start()
        defer { server.stop() }

        let firstDescriptor = try Self.connect(to: server.socketPath)
        defer { close(firstDescriptor) }
        let secondDescriptor = try Self.connect(to: server.socketPath)
        defer { close(secondDescriptor) }

        let firstRequest = MCPWireRequest(clientInfo: clientInfo, tool: "alpha", arguments: .null, requestID: "id-a")
        let secondRequest = MCPWireRequest(clientInfo: clientInfo, tool: "beta", arguments: .null, requestID: "id-b")

        try Self.writeRequest(secondRequest, to: secondDescriptor)
        try Self.writeRequest(firstRequest, to: firstDescriptor)

        let firstOutcome = try Self.readOutboundStream(from: firstDescriptor)
        let secondOutcome = try Self.readOutboundStream(from: secondDescriptor)

        #expect(firstOutcome.progress == [MCPWireProgress(requestID: "id-a", fraction: 0.5, message: "from:alpha")])
        #expect(firstOutcome.response == .result(requestID: "id-a", .string("echo:alpha")))
        #expect(secondOutcome.progress == [MCPWireProgress(requestID: "id-b", fraction: 0.5, message: "from:beta")])
        #expect(secondOutcome.response == .result(requestID: "id-b", .string("echo:beta")))
    }

    // MARK: - Рассогласование версии провода всё ещё читаемо после поднятой версии

    @Test("Рассогласование версии провода по-прежнему даёт читаемую ошибку под новым конвертом")
    func versionMismatchStillRespondsReadablyUnderNewEnvelope() throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = MCPSocketServer(socketDirectoryURL: directory) { request, _, _ in
            .result(requestID: request.requestID, .null)
        }
        try server.start()
        defer { server.stop() }

        let descriptor = try Self.connect(to: server.socketPath)
        defer { close(descriptor) }

        let staleVersion = KekosoMCPKit.wireProtocolVersion + 1
        let request = MCPWireRequest(
            protocolVersion: staleVersion, clientInfo: clientInfo, tool: "ping", arguments: .null, requestID: "req-4"
        )
        try Self.writeRequest(request, to: descriptor)

        let outcome = try Self.readOutboundStream(from: descriptor)
        #expect(outcome.progress.isEmpty)
        #expect(outcome.response == .failure(
            requestID: "req-4",
            .versionMismatch(helper: staleVersion, app: KekosoMCPKit.wireProtocolVersion)
        ))
        #expect(outcome.response?.outcome.wireErrorDescription?.contains("Restart the Kekoso MCP server") == true)
    }
}

// MARK: - Вспомогательные средства теста: временный каталог, сырые сокеты, конверт кадров

private extension MCPProgressTransportTests {
    static func makeTempDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "mcpprogress-\(UUID().uuidString.prefix(8))", isDirectory: true
        )
    }

    static func connect(to path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &address.sun_path) { rawPointer in
            let base = rawPointer.baseAddress?.assumingMemoryBound(to: CChar.self)
            for (index, byte) in pathBytes.enumerated() {
                base?[index] = byte
            }
        }

        let connectResult = withUnsafePointer(to: address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }

        // Таймаут чтения — без него зависший разбор подвесил бы прогон теста целиком, а не
        // просто провалил его.
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        return descriptor
    }

    static func writeRequest(_ request: MCPWireRequest, to descriptor: Int32) throws {
        let payload = try MCPValue.encoder.encode(MCPWireInboundFrame.request(request))
        let frame = MCPWireFraming.encode(payload)
        try frame.withUnsafeBytes { rawPointer in
            guard var pointer = rawPointer.baseAddress else { return }
            var remaining = rawPointer.count
            while remaining > 0 {
                let written = write(descriptor, pointer, remaining)
                if written > 0 {
                    remaining -= written
                    pointer += written
                    continue
                }
                if written < 0, errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    /// Тот же алгоритм, каким читает `MCPSocketClient.readResponse(from:progress:)` у
    /// настоящего хелпера: копит `MCPWireProgress` по пути, возвращается ровно на первом
    /// `MCPWireResponse` — ни байта дальше границы этого кадра не трогает.
    static func readOutboundStream(
        from descriptor: Int32
    ) throws -> (progress: [MCPWireProgress], response: MCPWireResponse?) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var collectedProgress: [MCPWireProgress] = []

        while true {
            while let frame = try MCPWireFraming.extractFrame(from: buffer) {
                buffer = frame.remainder
                switch try MCPValue.decoder.decode(MCPWireOutboundFrame.self, from: frame.payload) {
                case .progress(let wireProgress):
                    collectedProgress.append(wireProgress)
                case .response(let response):
                    return (collectedProgress, response)
                }
            }
            let bytesRead = chunk.withUnsafeMutableBytes { rawPointer -> Int in
                read(descriptor, rawPointer.baseAddress, rawPointer.count)
            }
            guard bytesRead > 0 else { return (collectedProgress, nil) }
            buffer.append(contentsOf: chunk[0..<bytesRead])
        }
    }
}

private extension MCPWireResponse.Outcome {
    /// Текст ошибки провода из исхода ответа — тест читает его так же, как читал бы агент,
    /// не разбирая `Outcome` вручную на каждый случай, где важен только текст.
    var wireErrorDescription: String? {
        guard case .error(let wireError) = self else { return nil }
        return wireError.errorDescription
    }
}
