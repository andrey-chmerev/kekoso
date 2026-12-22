//
//  MCPSocketClient.swift
//  KekosoMCP
//

import Darwin
import Foundation
import KekosoMCPKit

/// Клиентская сторона MCP-сокета — тело R5/R6 со стороны хелпера `kekoso-mcp`.
///
/// Голые BSD-сокеты, тем же протоколом, каким уже говорит `MCPSocketServer` на другом конце
/// провода (`Kekoso/Kekoso/Core/MCPSocketServer.swift`) — не `Network.framework`: раз обе
/// стороны уже обязаны совпасть в кадрировании и версии, вводить здесь второй сетевой язык
/// было бы лишней сущностью без единой причины.
///
/// Первое сообщение новому соединению одновременно и есть рукопожатие версий провода:
/// `MCPWireRequest.protocolVersion` летит в каждом запросе по умолчанию
/// (`KekosoMCPKit.wireProtocolVersion`), а приложение сверяет его на каждом кадре
/// (`MCPWireVersionLogic.validate` внутри `MCPSocketServer.handleFrame`) — отдельного кадра
/// рукопожатия протокол не заводит, потому что версия уже есть в первом же настоящем запросе.
///
/// **Изоляция.** Проект собран с `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` — стоит и на
/// таргете `KekosoMCP`. `connect(2)`/`read(2)`/`write(2)` — блокирующие системные вызовы,
/// а опрос сокета после холодного старта приложения (`MCPConnectLogic.pollingCeiling`) может
/// тянуться до двух минут. Окажись это на главном акторе или на кооперативном пуле Swift
/// Concurrency, поток оказался бы занят на всё это время и подвесил бы остальную работу
/// процесса — в частности, обработку параллельных вызовов инструментов. Поэтому вся
/// блокирующая часть выполняется на выделенных `Thread`, а наружу отдаётся асинхронный
/// интерфейс — тот же приём, что `MCPSocketServer.acceptLoop`/`MCPStdio.standardInputLines`.
public nonisolated final class MCPSocketClient: Sendable {
    /// Что пошло не так уже после того, как соединение установлено, — отдельно от
    /// `MCPConnectLogic.ConnectError`, который описывает отказ самого подключения.
    public enum ClientError: Error, Sendable {
        /// Приложение закрыло соединение, не дописав кадр ответа целиком.
        case connectionClosedUnexpectedly
    }

    private let socketPath: String
    private let launcher: MCPAppLauncher

    /// - Parameter applicationSupportDirectory: каталог `~/Library/Application Support`
    ///   пользователя, запустившего хелпер — не `Bundle.main.executableURL`-производный путь:
    ///   Application Support — не про сам хелпер, а про то, где приложение хранит свои данные.
    /// - Throws: `MCPConnectLogic.ConnectError.socketPathTooLong`, если путь сокета не
    ///   умещается в `sockaddr_un.sun_path` — проверяется один раз при создании клиента,
    ///   а не на каждом вызове: путь не меняется между вызовами одного процесса.
    public init(
        applicationSupportDirectory: URL = MCPSocketClient.defaultApplicationSupportDirectory(),
        launcher: MCPAppLauncher = MCPAppLauncher()
    ) throws {
        let path = MCPConnectLogic.socketPath(applicationSupportDirectory: applicationSupportDirectory)
        try MCPConnectLogic.validateSocketPathLength(path)
        self.socketPath = path
        self.launcher = launcher
    }

    /// Стандартный каталог Application Support пользователя. Не `Bundle.main` — у `kekoso-mcp`
    /// собственный bundle id (`app.kekoso.Kekoso.mcp`), не тот, под которым приложение хранит
    /// свой сокет (`app.kekoso.Kekoso`, см. `MCPConnectLogic.hostApplicationSupportDirectoryName`).
    public static func defaultApplicationSupportDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
    }

    /// Отправляет один запрос провода работающему приложению, поднимая его самостоятельно,
    /// если сокет ещё не слушает.
    ///
    /// - Parameter progress: зовётся на каждый кадр `MCPWireProgress`, пришедший до финального
    ///   ответа на этот же запрос (см. `MCPWireOutboundFrame`) — с выделенного потока обмена,
    ///   не с вызывающего актора; по умолчанию прогресс отбрасывается тем, кому он не нужен.
    /// - Throws: `MCPConnectLogic.ConnectError` — если приложение не удалось поднять или
    ///   дождаться; `ClientError.connectionClosedUnexpectedly` — если соединение оборвалось
    ///   на середине кадра; `MCPWireError.versionMismatch` — если приложение ответило
    ///   рассогласованием версии провода (текст ошибки уже объясняет, что делать, —
    ///   `MCPWireError.errorDescription`).
    public func send(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void = { _ in }
    ) async throws -> MCPWireResponse {
        let descriptor = try await connectDescriptor()
        let response: MCPWireResponse
        do {
            response = try await Self.runBlocking {
                try Self.exchange(request: request, over: descriptor, progress: progress)
            }
        } catch {
            close(descriptor)
            throw error
        }
        close(descriptor)

        if case .error(let wireError) = response.outcome, case .versionMismatch = wireError {
            throw wireError
        }
        return response
    }

    /// Шлёт приложению кадр отмены (REV-1) для уже отправленного `requestID` — с **новым**
    /// соединением, не с тем, что несёт исходный запрос: то соединение занято блокирующим
    /// `readResponse`, который висит в `read(2)` до финального ответа на исходный вызов, и
    /// именно эту блокировку отмена обязана обогнать (см. doc-комментарий
    /// `MCPWireCancellation`). Fire-and-forget по проводу — ответа на этот кадр не бывает
    /// вовсе, поэтому здесь нечего ни ждать, ни разбирать.
    ///
    /// Не поднимает приложение, если сокет недоступен (в отличие от `send`): если приложение не
    /// слушает сокет, значит либо оно не запущено — и отменять там нечего, — либо сокет
    /// временно недоступен, и в обоих случаях бессмысленно тратить секунды холодного старта
    /// ради уведомления о том, что уже, вероятно, не выполняется. Отказ молчаливый по той же
    /// причине: вызывающий (`MCPCallProxy.handleCancellation`) уже сам снял локальную задачу
    /// через `Task.cancel()` независимо от того, доехал ли этот кадр.
    public func cancel(requestID: String) async {
        guard let descriptor = try? await Self.runBlocking({ try Self.connectOnce(path: self.socketPath) }) else {
            return
        }
        _ = try? await Self.runBlocking {
            try Self.sendCancellation(requestID: requestID, over: descriptor)
        }
        close(descriptor)
    }

    /// Уже открытый дескриптор — если сокет слушает сразу; иначе поднимает приложение и ждёт.
    private func connectDescriptor() async throws -> Int32 {
        if let descriptor = try? await Self.runBlocking({ try Self.connectOnce(path: self.socketPath) }) {
            return descriptor
        }
        try await launcher.launchHostApplication()
        return try await waitForSocketReady()
    }

    /// Один выделенный поток на весь опрос, а не по потоку на попытку: опрос может занимать
    /// десятки секунд (холодный старт с загрузкой модели распознавания), и плодить
    /// короткоживущие потоки на каждые полсекунды не имеет смысла.
    private func waitForSocketReady() async throws -> Int32 {
        let path = socketPath
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                let start = Date()
                while true {
                    if let descriptor = try? Self.connectOnce(path: path) {
                        continuation.resume(returning: descriptor)
                        return
                    }
                    let elapsed = Date().timeIntervalSince(start)
                    guard MCPConnectLogic.shouldContinuePolling(elapsed: elapsed) else {
                        continuation.resume(
                            throwing: MCPConnectLogic.ConnectError.timedOutWaitingForApp(afterSeconds: elapsed)
                        )
                        return
                    }
                    Thread.sleep(forTimeInterval: MCPConnectLogic.pollingInterval)
                }
            }
            thread.name = "app.kekoso.kekoso-mcp.socket-poll"
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    /// Переносит блокирующую работу на выделенный поток и мостит результат обратно в
    /// async/await — см. doc-комментарий типа о том, почему это не `Task.detached`
    /// (кооперативный пул тоже не годится для блокирующих системных вызовов).
    private static func runBlocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            thread.name = "app.kekoso.kekoso-mcp.socket-client"
            thread.stackSize = 1 << 20
            thread.start()
        }
    }
}

// MARK: - Голый BSD-сокет

private nonisolated extension MCPSocketClient {
    static func connectOnce(path: String) throws -> Int32 {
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
        return descriptor
    }

    static func exchange(
        request: MCPWireRequest,
        over descriptor: Int32,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) throws -> MCPWireResponse {
        let payload = try MCPValue.encoder.encode(MCPWireInboundFrame.request(request))
        try writeFrame(MCPWireFraming.encode(payload), to: descriptor)
        return try readResponse(from: descriptor, progress: progress)
    }

    /// Один кадр отмены, без ответа — см. doc-комментарий `MCPSocketClient.cancel(requestID:)`.
    static func sendCancellation(requestID: String, over descriptor: Int32) throws {
        let cancellation = MCPWireInboundFrame.cancellation(MCPWireCancellation(requestID: requestID))
        let payload = try MCPValue.encoder.encode(cancellation)
        try writeFrame(MCPWireFraming.encode(payload), to: descriptor)
    }

    /// Дописывает кадр целиком, с собственным повтором при `EINTR` и при частичной записи —
    /// длина запроса заранее неизвестна, и `write(2)` вправе отдать меньше байт, чем попросили.
    static func writeFrame(_ frame: Data, to descriptor: Int32) throws {
        try frame.withUnsafeBytes { rawPointer in
            guard var pointer = rawPointer.baseAddress else { return }
            var remaining = rawPointer.count
            while remaining > 0 {
                let written = Darwin.write(descriptor, pointer, remaining)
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

    /// Читает поток исходящих кадров одного обмена: любое число `MCPWireProgress` наружу через
    /// `progress`, до ровно одного `MCPWireResponse`, на котором чтение обязано остановиться —
    /// ни разбирать, ни ждать байт дальше него для этого обмена не нужно (см. doc-комментарий
    /// `MCPWireOutboundFrame`).
    static func readResponse(
        from descriptor: Int32,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) throws -> MCPWireResponse {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            while let frame = try MCPWireFraming.extractFrame(from: buffer) {
                buffer = frame.remainder
                switch try MCPValue.decoder.decode(MCPWireOutboundFrame.self, from: frame.payload) {
                case .progress(let wireProgress):
                    progress(wireProgress)
                case .response(let response):
                    return response
                }
            }
            let bytesRead = chunk.withUnsafeMutableBytes { rawPointer -> Int in
                read(descriptor, rawPointer.baseAddress, rawPointer.count)
            }
            guard bytesRead > 0 else {
                throw ClientError.connectionClosedUnexpectedly
            }
            buffer.append(contentsOf: chunk[0..<bytesRead])
        }
    }
}
