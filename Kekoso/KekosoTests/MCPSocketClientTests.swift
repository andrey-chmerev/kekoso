//
//  MCPSocketClientTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Darwin
import Foundation
import KekosoMCPKit

/// Клиентская сторона MCP-сокета (`KekosoMCP/MCPSocketClient.swift`,
/// `KekosoMCP/MCPAppLauncher.swift`) живёт в таргете хелпера, который `KekosoTests` не
/// линкует (см. doc-комментарий `MCPConnectLogic`) — поэтому здесь проверяется её чистая
/// часть (`MCPConnectLogic`) целиком плюс настоящий обмен через сокет, поднятый самим тестом,
/// со стороны `MCPSocketServer`: это тот же провод, которым будет говорить настоящий клиент,
/// собранный из проверенных здесь кирпичей.
@Suite("Клиент MCP-сокета — путь сокета, потолок опроса и обмен по проводу")
struct MCPSocketClientTests {
    private let clientInfo = MCPClientInfo(name: "test-client", version: "1.0")

    // MARK: - Путь сокета и лимит sun_path (Done: явная проверка лимита)

    @Test("Обычное имя пользователя укладывается в лимит sun_path с запасом")
    func typicalUsernameFitsSocketPathLimit() throws {
        let directory = URL(fileURLWithPath: "/Users/sample/Library/Application Support", isDirectory: true)
        let path = MCPConnectLogic.socketPath(applicationSupportDirectory: directory)

        try MCPConnectLogic.validateSocketPathLength(path)
        #expect(path.utf8.count < MCPConnectLogic.socketPathByteLimit)
    }

    @Test("Длинное имя пользователя проваливает путь сокета с точными числами, а не молчаливым усечением")
    func longUsernameFailsSocketPathLengthExplicitly() {
        let longUsername = String(repeating: "a", count: 90)
        let directory = URL(
            fileURLWithPath: "/Users/\(longUsername)/Library/Application Support", isDirectory: true
        )
        let path = MCPConnectLogic.socketPath(applicationSupportDirectory: directory)
        let expectedLength = path.utf8.count

        #expect(throws: MCPConnectLogic.ConnectError.socketPathTooLong(
            path: path, length: expectedLength, limit: MCPConnectLogic.socketPathByteLimit - 1
        )) {
            try MCPConnectLogic.validateSocketPathLength(path)
        }
    }

    // MARK: - Потолок опроса — не жёсткий таймаут-догадка, а измеримая граница

    @Test("Опрос продолжается строго до потолка и не дальше")
    func pollingStopsExactlyAtCeiling() {
        #expect(MCPConnectLogic.shouldContinuePolling(elapsed: 0, ceiling: 10))
        #expect(MCPConnectLogic.shouldContinuePolling(elapsed: 9.9, ceiling: 10))
        #expect(!MCPConnectLogic.shouldContinuePolling(elapsed: 10, ceiling: 10))
        #expect(!MCPConnectLogic.shouldContinuePolling(elapsed: 15, ceiling: 10))
    }

    @Test("Потолок опроса по умолчанию измеряется минутами, а не секундами")
    func defaultCeilingIsMinutesNotSeconds() {
        // 10-секундный лимит Codex относится только к рукопожатию, которое хелпер обслуживает
        // сам без подъёма приложения (см. `MCPHandshake`) — опрос сокета обязан пережить его
        // с большим запасом, иначе холодный старт с загрузкой модели никогда не уложится.
        #expect(MCPConnectLogic.pollingCeiling >= 60)
    }

    // MARK: - Тексты ошибок для агента (Done: внятные сообщения вместо зависания)

    @Test("Рассогласование версии провода просит перезапустить MCP-сервер")
    func versionMismatchAsksToRestartServer() {
        let error = MCPWireError.versionMismatch(helper: 2, app: 1)
        #expect(error.errorDescription?.contains("Restart the Kekoso MCP server") == true)
    }

    @Test("Отказ Launch Services просит открыть Kekoso вручную, а не зависает")
    func launchServicesFailureAsksToOpenAppManually() {
        let error = MCPConnectLogic.ConnectError.launchServicesUnavailable
        #expect(error.errorDescription?.contains("open Kekoso") == true)
    }

    @Test("Истечение потолка опроса тоже просит открыть Kekoso вручную")
    func pollingTimeoutAsksToOpenAppManually() {
        let error = MCPConnectLogic.ConnectError.timedOutWaitingForApp(afterSeconds: 120)
        #expect(error.errorDescription?.contains("open Kekoso") == true)
    }

    // MARK: - Вычисление бандла хелпера из его собственного пути (Done: подъём без активации)

    @Test("Путь хелпера внутри Kekoso.app даёт корректный бандл приложения")
    func hostBundleURLResolvesFromHelperExecutable() {
        let executable = URL(fileURLWithPath: "/Applications/Kekoso.app/Contents/MacOS/kekoso-mcp")
        let bundle = MCPConnectLogic.hostApplicationBundleURL(fromHelperExecutable: executable)
        #expect(bundle?.path == "/Applications/Kekoso.app")
    }

    @Test("Путь вне раскладки Contents/MacOS не даёт угадать .app наугад")
    func unexpectedExecutableLayoutReturnsNil() {
        let executable = URL(fileURLWithPath: "/usr/local/bin/kekoso-mcp")
        #expect(MCPConnectLogic.hostApplicationBundleURL(fromHelperExecutable: executable) == nil)
    }

    // MARK: - Реальный обмен через сокет, поднятый самим тестом

    @Test("Реальный обмен через сокет: обычный запрос доезжает и получает результат")
    func realSocketExchangeReturnsResult() throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = MCPSocketServer(socketDirectoryURL: directory) { request, _, _ in
            .result(requestID: request.requestID, .string("echo:\(request.tool)"))
        }
        try server.start()
        defer { server.stop() }

        let descriptor = try Self.connect(to: server.socketPath)
        defer { close(descriptor) }

        let request = MCPWireRequest(clientInfo: clientInfo, tool: "ping", arguments: .null, requestID: "id-1")
        try Self.writeRequest(request, to: descriptor)

        let response = try #require(Self.readResponse(from: descriptor))
        #expect(response == .result(requestID: "id-1", .string("echo:ping")))
    }

    @Test("Реальный обмен через сокет: рассогласование версии провода отдаёт ошибку с готовым текстом")
    func realSocketExchangeSurfacesVersionMismatchWithReadableText() throws {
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
            protocolVersion: staleVersion, clientInfo: clientInfo, tool: "ping", arguments: .null, requestID: "id-2"
        )
        try Self.writeRequest(request, to: descriptor)

        let response = try #require(Self.readResponse(from: descriptor))
        guard case .error(let wireError) = response.outcome else {
            Issue.record("ожидалась ошибка рассогласования версии, получено \(response)")
            return
        }
        #expect(wireError == .versionMismatch(helper: staleVersion, app: KekosoMCPKit.wireProtocolVersion))
        #expect(wireError.errorDescription?.contains("Restart the Kekoso MCP server") == true)
    }
}

// MARK: - Вспомогательные средства теста: временный каталог, сырые сокеты, кадрирование

private extension MCPSocketClientTests {
    /// Короткое имя каталога — тот же довод, что и в `MCPSocketServerTests.makeTempDirectory`:
    /// `sockaddr_un.sun_path` ограничен 104 байтами целиком, длинное имя каталога съело бы
    /// весь оставшийся запас раньше, чем дело дойдёт до проверяемого кода.
    static func makeTempDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "mcpclient-\(UUID().uuidString.prefix(8))", isDirectory: true
        )
    }

    /// Голый клиентский `connect(2)` на `AF_UNIX` — тот же протокол сокета, каким будет
    /// говорить настоящий хелпер.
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

    /// Читает кадры до первого `MCPWireResponse` включительно, пропуская `MCPWireProgress`
    /// по пути — эти тесты проверяют путь сокета и версию провода, не прогресс сам по себе
    /// (см. `MCPProgressTransportTests` для него).
    static func readResponse(from descriptor: Int32) -> MCPWireResponse? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            // `try?` на бросающей функции, возвращающей опционал, схлопывается в один
            // опционал — второго разворота тут не нужно.
            while let frame = try? MCPWireFraming.extractFrame(from: buffer) {
                buffer = frame.remainder
                guard let outbound = try? MCPValue.decoder.decode(MCPWireOutboundFrame.self, from: frame.payload)
                else { return nil }
                if case .response(let response) = outbound { return response }
            }
            let bytesRead = chunk.withUnsafeMutableBytes { rawPointer -> Int in
                read(descriptor, rawPointer.baseAddress, rawPointer.count)
            }
            guard bytesRead > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<bytesRead])
        }
    }
}
