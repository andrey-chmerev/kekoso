//
//  MCPSocketServerTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Darwin
import Foundation
import KekosoMCPKit

@Suite("Сокет-сервер MCP — приём соединений, проверка собеседника и версии провода")
struct MCPSocketServerTests {
    private let clientInfo = MCPClientInfo(name: "test-client", version: "1.0")

    @Test("Подпись помощника должна принадлежать команде текущей сборки",
          arguments: ["ABC1234XYZ", "ZZZ9876543"])
    func signingTeam(_ team: String) throws {
        let requirement = try MCPPeerIdentity.peerRequirement(for: team)
        #expect(requirement == #"anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#)
    }

    @Test("Без корректной команды подписи MCP закрыт")
    func missingSigningTeam() {
        for team: String? in [nil, "", "ABCDE", "ABCDEFGHIJK", "123456789\n", "123456789\"", "123456789é"] {
            #expect(throws: MCPPeerIdentity.VerificationError.self) {
                try MCPPeerIdentity.peerRequirement(for: team)
            }
        }
    }

    // MARK: - Живучесть главного актора

    @Test("Главное окно остаётся отзывчивым, пока сокет простаивает без клиентов")
    func mainActorStaysResponsiveWhileSocketIsIdle() async throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = MCPSocketServer(socketDirectoryURL: directory) { request, _, _ in
            .result(requestID: request.requestID, .null)
        }
        try server.start()
        defer { server.stop() }

        // Полностью блокирующая реализация (`accept` на главном акторе) никогда не отдала бы
        // управление сюда: клиентов нет, и сокет простаивает вечно. Тест не ждёт ответа сам,
        // а гонится с независимым таймером, чтобы зависание провалило тест, а не подвесило
        // прогон целиком.
        //
        // Предел намеренно велик и проверяет **живучесть**, а не скорость. Прежние 300 мс
        // мерили загруженность машины: под полным прогоном здоровая реализация в них не
        // укладывалась, и тест врал примерно раз из шести. Заблокированный главный актор
        // не ответит НИКОГДА, поэтому запас в секундах ничего не ослабляет — он лишь
        // перестаёт называть медленную машину сломанным кодом.
        let flag = Self.ResponseFlag()
        Task {
            await MainActor.run {}
            flag.markResponded()
        }
        let deadline = Date().addingTimeInterval(10)
        while !flag.hasResponded, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(flag.hasResponded, "главный актор не ответил за 10 с — цикл accept блокирует его")
    }

    // MARK: - Проверка собеседника (R5a)

    @Test("Соединение от процесса с чужой подписью отвергается без ответа")
    func connectionFromDifferentlySignedProcessIsRejected() throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let handlerFlag = Self.ResponseFlag()
        let server = MCPSocketServer(socketDirectoryURL: directory) { request, _, _ in
            handlerFlag.markResponded()
            return .result(requestID: request.requestID, .null)
        }
        try server.start()
        defer { server.stop() }

        // `/usr/bin/nc` — системный бинарник Apple, подписанный не нашей командой разработки
        // (`TeamIdentifier=not set`, проверено `codesign -dvvv /usr/bin/nc`): тот самый «чужой
        // код с тем же UID», от которого права каталога 0700 не защищают (Pitfall 18).
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        process.arguments = ["-w", "2", "-U", server.socketPath]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        try process.run()

        let request = MCPWireRequest(clientInfo: clientInfo, tool: "ping", arguments: .null, requestID: "rejected-1")
        let payload = try MCPValue.encoder.encode(MCPWireInboundFrame.request(request))
        let frame = MCPWireFraming.encode(payload)
        stdinPipe.fileHandleForWriting.write(frame)
        try? stdinPipe.fileHandleForWriting.close()

        process.waitUntilExit()
        let output = stdoutPipe.fileHandleForReading.readDataToEndOfFile()

        #expect(output.isEmpty, "отвергнутый собеседник не должен получить ни байта ответа")
        #expect(!handlerFlag.hasResponded, "обработчик не должен вызываться для отвергнутого собеседника")
    }

    // MARK: - Несколько одновременных соединений

    @Test("Несколько одновременных соединений обслуживаются без смешивания ответов")
    func concurrentConnectionsDoNotMixResponses() throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = MCPSocketServer(socketDirectoryURL: directory) { request, _, _ in
            .result(requestID: request.requestID, .string("echo:\(request.tool)"))
        }
        try server.start()
        defer { server.stop() }

        let firstDescriptor = try Self.connect(to: server.socketPath)
        defer { close(firstDescriptor) }
        let secondDescriptor = try Self.connect(to: server.socketPath)
        defer { close(secondDescriptor) }

        let firstRequest = MCPWireRequest(
            clientInfo: clientInfo, tool: "alpha", arguments: .null, requestID: "id-alpha"
        )
        let secondRequest = MCPWireRequest(
            clientInfo: clientInfo, tool: "beta", arguments: .null, requestID: "id-beta"
        )

        try Self.writeRequest(secondRequest, to: secondDescriptor)
        try Self.writeRequest(firstRequest, to: firstDescriptor)

        let firstResponse = try #require(Self.readResponse(from: firstDescriptor))
        let secondResponse = try #require(Self.readResponse(from: secondDescriptor))

        #expect(firstResponse == .result(requestID: "id-alpha", .string("echo:alpha")))
        #expect(secondResponse == .result(requestID: "id-beta", .string("echo:beta")))
    }

    // MARK: - Каталог недоступен на запись

    @Test("Недоступный на запись каталог даёт видимую ошибку, а не молчаливый неподъём")
    func unwritableParentDirectoryFailsVisibly() throws {
        let parentDirectory = Self.makeTempDirectory()
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        defer {
            _ = chmod(parentDirectory.path, 0o700)
            try? FileManager.default.removeItem(at: parentDirectory)
        }
        #expect(chmod(parentDirectory.path, 0o500) == 0)

        let socketDirectory = parentDirectory.appendingPathComponent("mcp-socket-dir", isDirectory: true)
        let server = MCPSocketServer(socketDirectoryURL: socketDirectory) { request, _, _ in
            .result(requestID: request.requestID, .null)
        }

        #expect(throws: MCPSocketServer.ServerError.self) {
            try server.start()
        }
    }

    // MARK: - Рассогласование версии провода (R6)

    @Test("Рассогласование версии провода отвечает ошибкой и закрывает соединение")
    func wireVersionMismatchRespondsWithErrorAndCloses() throws {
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
            protocolVersion: staleVersion, clientInfo: clientInfo, tool: "ping", arguments: .null, requestID: "stale-1"
        )
        try Self.writeRequest(request, to: descriptor)

        let response = try #require(Self.readResponse(from: descriptor))
        #expect(response == .failure(
            requestID: "stale-1",
            .versionMismatch(helper: staleVersion, app: KekosoMCPKit.wireProtocolVersion)
        ))

        // Соединение обязано закрыться вслед за ответом об ошибке версии — второе чтение
        // должно вернуть конец потока, а не повиснуть в ожидании нового кадра.
        #expect(Self.readResponse(from: descriptor) == nil)
    }

    // MARK: - Кадр отмены доходит до исполняющегося вызова (REV-1)

    @Test("Кадр отмены доходит до вызова: Task.isCancelled наблюдаем, сообщений после отмены не уходит (AC5)")
    func cancellationFrameReachesRunningCallAndSilencesFurtherMessages() async throws {
        let directory = Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Флаг, независимый от того, что уходит по проводу: AC5 требует полного молчания
        // после отмены, значит сам факт «исполнение увидело Task.isCancelled» обязан
        // проверяться каналом, который не зависит от сокета вовсе.
        let observedCancellation = Self.ResponseFlag()

        // Готовность обработчика — не догадка по времени, а сигнал: тест обязан отправить
        // отмену ПОСЛЕ того, как сервер принял соединение и зарегистрировал колбэк отмены.
        // Прежняя версия спала 50 мс в надежде, что этого хватит, и под нагрузкой полного
        // прогона врала примерно в половине случаев.
        let handlerRegistered = DispatchSemaphore(value: 0)

        let server = MCPSocketServer(socketDirectoryURL: directory) { request, _, registerCancellation in
            let finished = DispatchSemaphore(value: 0)
            // `Task.detached`, не голый `Task { ... }`: этот тест проверяет проводку самого
            // сервера, а не то, на каком акторе исполняется настоящий обработчик инструмента —
            // тот выбор уже сделан и проверяется в `AppEnvironment.makeMCPRequestHandler`.
            // `Task.detached` намеренно не наследует изоляцию по умолчанию проекта
            // (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`), которую голый `Task` унаследовал бы.
            let task = Task.detached {
                // Ждём отмену опросом с большим потолком, а не фиксированным сном: проверяется
                // ЖИВУЧЕСТЬ («отмена доходит»), а не скорость машины. Неотменённая задача
                // досидит до потолка и оставит флаг снятым — тест честно упадёт.
                let deadline = Date().addingTimeInterval(10)
                while !Task.isCancelled, Date() < deadline {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
                if Task.isCancelled {
                    observedCancellation.markResponded()
                }
                finished.signal()
            }
            registerCancellation { task.cancel() }
            handlerRegistered.signal()
            finished.wait()
            return .result(requestID: request.requestID, .null)
        }
        try server.start()
        defer { server.stop() }

        let requestDescriptor = try Self.connect(to: server.socketPath)
        defer { close(requestDescriptor) }
        let request = MCPWireRequest(
            clientInfo: clientInfo, tool: "transcribe", arguments: .null, requestID: "cancel-1"
        )
        try Self.writeRequest(request, to: requestDescriptor)

        // Соединение самого запроса занято блокирующим чтением ответа (как и у настоящего
        // `MCPSocketClient.send`) — отмена обязана прийти новым, отдельным соединением.
        #expect(
            handlerRegistered.wait(timeout: .now() + 10) == .success,
            "сервер не принял запрос и не зарегистрировал отмену за 10 с"
        )
        let cancelDescriptor = try Self.connect(to: server.socketPath)
        try Self.writeCancellation(requestID: "cancel-1", to: cancelDescriptor)
        close(cancelDescriptor)

        #expect(
            Self.readResponse(from: requestDescriptor) == nil,
            "после отмены по этому requestId не должно уйти ни одного сообщения (AC5)"
        )
        #expect(
            observedCancellation.hasResponded,
            "исполнение обязано увидеть Task.isCancelled == true после кадра отмены"
        )
    }

    // MARK: - Реестр отменённых requestID ограничен по размеру (REV-20)

    @Test("Реестр отменённых requestID не растёт неограниченно, но отмена продолжает подавлять сообщения")
    func cancelledRequestRegistryEvictsOldestButKeepsRecentCancellationsEffective() {
        // Малая ёмкость — тем же приёмом, что `TranscriptionQueue.completionResultsCapacity`:
        // реальный предел (`defaultCancelledCapacity` = 200) проверять сотнями поддельных отмен
        // незачем, поведение вытеснения видно и на трёх записях.
        let registry = MCPActiveCallRegistry(cancelledCapacity: 3)

        // Пять кадров отмены на идентификаторы, которых никто никогда не регистрировал через
        // `register(requestID:cancel:)` — ровно тот случай из REV-20 (выдуманный, повторный или
        // запоздалый кадр отмены от агента), которым множество прежде пополнялось безусловно
        // и безостановочно.
        for index in 0..<5 {
            registry.cancel(requestID: "fake-\(index)")
        }

        #expect(
            !registry.isCancelled(requestID: "fake-0"),
            "старейшая запись обязана быть вытеснена сверх cancelledCapacity — множество не растёт неограниченно"
        )
        #expect(
            !registry.isCancelled(requestID: "fake-1"),
            "вторая по возрасту запись обязана быть вытеснена сверх cancelledCapacity"
        )
        #expect(
            registry.isCancelled(requestID: "fake-4"),
            """
            отмена продолжает подавлять сообщения по недавнему requestID — вытеснение задевает
            только самые старые записи, а не отменённый идентификатор, который ещё нужен
            """
        )
    }
}

// MARK: - Вспомогательные средства теста: временный каталог, сырые сокеты, кадрирование

private extension MCPSocketServerTests {
    /// Короткое имя каталога, а не полный `UUID`: `sockaddr_un.sun_path` ограничен 104 байтами
    /// целиком, а `FileManager.default.temporaryDirectory` на macOS сама по себе уже держит
    /// около полусотни байт (`/var/folders/.../T/`) — длинное имя каталога съело бы весь
    /// оставшийся запас раньше, чем дело дойдёт до проверяемого кода (RF8, research.md).
    static func makeTempDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "mcpsock-\(UUID().uuidString.prefix(8))", isDirectory: true
        )
    }

    /// Флаг, потокобезопасный собственной блокировкой, — читается из независимого таймера,
    /// пока проверяемый `Task` может так и не завершиться (см. тест живучести главного актора).
    ///
    /// `nonisolated` явно: его пишут и читают из фоновых `Thread`/`Task.detached`, не с
    /// главного актора, — без пометки тип унаследовал бы `@MainActor` умолчанием проекта, и
    /// запись из фонового потока стала бы предупреждением («нельзя обратиться к
    /// main actor-изолированному члену вне изоляции»), хотя тип и так синхронизирован
    /// собственным `NSLock`. Без этой пометки запись `observedCancellation.markResponded()`
    /// в тесте отмены (см. ниже) либо предупреждала бы компилятором, либо реально не доходила
    /// вовремя — этот класс изначально писался с расчётом ровно на такой кросс-акторный доступ.
    nonisolated final class ResponseFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        func markResponded() {
            lock.lock()
            value = true
            lock.unlock()
        }

        var hasResponded: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    /// Голый клиентский `connect(2)` на `AF_UNIX` — тест обязан говорить с сервером тем же
    /// протоколом сокета, каким будет говорить настоящий хелпер, а не эмулировать его иначе.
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

        // Таймаут чтения: без него `read(2)` на кадре, который сервер решил не присылать,
        // повис бы навсегда и подвесил бы прогон теста, а не просто провалил его.
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        return descriptor
    }

    static func writeRequest(_ request: MCPWireRequest, to descriptor: Int32) throws {
        let payload = try MCPValue.encoder.encode(MCPWireInboundFrame.request(request))
        let frame = MCPWireFraming.encode(payload)
        frame.withUnsafeBytes { rawPointer in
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
                break
            }
        }
    }

    /// Кадр отмены на новом соединении — тем же приёмом, каким его отправляет настоящий
    /// `MCPSocketClient.cancel(requestID:)` (см. её doc-комментарий): fire-and-forget, без
    /// чтения ответа вовсе.
    static func writeCancellation(requestID: String, to descriptor: Int32) throws {
        let payload = try MCPValue.encoder.encode(
            MCPWireInboundFrame.cancellation(MCPWireCancellation(requestID: requestID))
        )
        let frame = MCPWireFraming.encode(payload)
        frame.withUnsafeBytes { rawPointer in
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
                break
            }
        }
    }

    /// Читает кадры до первого `MCPWireResponse` включительно, пропуская `MCPWireProgress`
    /// по пути (эти тесты не проверяют прогресс сами — см. `MCPProgressTransportTests` для
    /// него). `nil` означает конец потока (сервер закрыл соединение) либо таймаут чтения —
    /// оба случая тест различает по контексту вызова.
    static func readResponse(from descriptor: Int32) -> MCPWireResponse? {
        var buffer = Data()
        while true {
            while let frame = try? MCPWireFraming.extractFrame(from: buffer) {
                buffer = frame.remainder
                guard let outbound = try? MCPValue.decoder.decode(MCPWireOutboundFrame.self, from: frame.payload)
                else { return nil }
                if case .response(let response) = outbound { return response }
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let bytesRead = chunk.withUnsafeMutableBytes { rawPointer in
                read(descriptor, rawPointer.baseAddress, rawPointer.count)
            }
            guard bytesRead > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<bytesRead])
        }
    }
}
