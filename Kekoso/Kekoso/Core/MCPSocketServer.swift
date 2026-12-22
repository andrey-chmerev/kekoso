//
//  MCPSocketServer.swift
//  Kekoso
//

import Darwin
import Foundation
import KekosoMCPKit
import os

/// Слушающая сторона MCP-сокета внутри работающего приложения — тело R5/R5a/R6.
///
/// **Изоляция.** Проект собран с `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` (стоит во всех
/// шести конфигурациях): тип без явной пометки унаследовал бы главный актор молча, а
/// `accept(2)`/`read(2)` внутри — блокирующие системные вызовы, не точки приостановки. Окажись
/// цикл приёма на главном акторе, окно приложения вставало бы не эпизодически на долгом
/// вызове, а **всё время, пока сокет ждёт соединения** — то есть почти всегда. Поэтому тип
/// объявлен `nonisolated` явно, а цикл `accept`/`read` живёт на выделенных `Thread`— по одному
/// на приём и по одному на каждое соединение, а не в кооперативном пуле Swift Concurrency
/// (тот же довод, что у `MCPStdio.standardInputLines`: блокирующее чтение обязано платить
/// своим потоком, а не чужим, иначе рано или поздно исчерпает пул целиком).
///
/// **Голые BSD-сокеты, не `NWListener`.** `Network.framework` не отдаёт дескриптор принятого
/// соединения, а `MCPPeerIdentity` требует именно его — без дескриптора `getpeereid`/
/// `getsockopt(..., LOCAL_PEERTOKEN)` невозможны, и R5a осталось бы невыполнимым.
///
/// **Сервер никого не диспетчеризует.** Он принимает соединение, проверяет собеседника
/// (`MCPPeerIdentity.verify`, один раз при `accept`, не на каждом сообщении — обе его проверки
/// завязаны на состояние процесса на момент соединения) и версию провода
/// (`MCPWireVersionLogic.validate`, на каждом кадре — версия летит в каждом запросе намеренно,
/// см. doc-комментарий `MCPWireRequest`), читает кадр целиком и отдаёт декодированный запрос
/// наружу через инжектируемый `requestHandler`. Сам обработчик (`MCPToolService`) — отдельная
/// задача плана, здесь его нет и не должно быть.
///
/// `@unchecked Sendable` явно: `acceptLoop(listenDescriptor:)` запускается в `Thread { [weak
/// self] in ... }` (см. `start()`), и это замыкание `@Sendable` — захват `self` без пометки
/// типа был бы предупреждением REV-18 («некому доказать компилятору, что тип потокобезопасен»),
/// хотя всё мутируемое состояние (`listenDescriptor`, `boundSocketPath`) и так синхронизировано
/// собственным `stateLock` (см. её doc-комментарий ниже), а не главным актором.
nonisolated final class MCPSocketServer: @unchecked Sendable {
    /// Имя файла сокета внутри каталога. Каталог — параметр конструктора (тесты поднимают его
    /// во временном каталоге, не в реальном Application Support), а имя файла — нет: обе
    /// стороны провода обязаны заранее договориться об одном и том же имени.
    static let socketFileName = "mcp.sock"

    /// Что именно помешало серверу подняться или принять решение — каждый кейс называет ровно
    /// тот шаг, на котором произошёл отказ, вместо одной обезличенной ошибки на все случаи.
    enum ServerError: Error {
        case directoryUnavailable(path: String, errno: Int32)
        case socketPathTooLong(path: String, length: Int, limit: Int)
        case socketCreationFailed(errno: Int32)
        case bindFailed(path: String, errno: Int32)
        case permissionFailed(path: String, errno: Int32)
        case listenFailed(errno: Int32)
    }

    /// Провод, декодированный ровно до `MCPWireRequest`, а не сырые байты: версия уже
    /// проверена этим сервером, обработчику остаётся только бизнес-логика вызова инструмента.
    ///
    /// Второй параметр — колбэк отправки прогресса по тому же соединению, вызываемый
    /// обработчиком любое число раз до возврата финального ответа. Сервер сам сериализует его
    /// с записью ответа (см. `serve(clientDescriptor:requestHandler:logger:)`) — обработчику
    /// достаточно звать его синхронно, не заботясь о том, что ещё пишет в тот же дескриптор.
    ///
    /// Третий параметр (REV-1) — регистрация колбэка отмены для *этого* `requestID`: обработчик
    /// зовёт его один раз, до начала долгой работы, передавая свой собственный способ прервать
    /// её (в `AppEnvironment.makeMCPRequestHandler(toolService:)` это `Task.cancel()` вокруг
    /// вызова `MCPToolService.handle`). Сервер хранит этот колбэк и зовёт его сам, если по тому
    /// же `requestID` придёт кадр `MCPWireInboundFrame.cancellation` — с **любого** другого
    /// соединения, не обязательно с того, что несёт сам исполняющийся запрос (см.
    /// doc-комментарий `MCPWireCancellation`). Регистрация — забота обработчика, а не сервера:
    /// только обработчик знает, что именно способно прервать его конкретную работу.
    typealias RequestHandler = @Sendable (
        _ request: MCPWireRequest,
        _ progress: @escaping @Sendable (MCPWireProgress) -> Void,
        _ registerCancellation: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) -> MCPWireResponse

    let socketDirectoryURL: URL
    private let requestHandler: RequestHandler
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "mcp-socket")

    /// Один реестр исполняющихся вызовов на весь сервер, не на соединение: кадр отмены (REV-1)
    /// приходит новым соединением, отдельным от того, что несёт сам исполняющийся запрос (см.
    /// doc-комментарий `MCPWireCancellation`), и обязан найти запись, оставленную ДРУГИМ
    /// потоком приёма. Общий для всех соединений экземпляр, а не локальная переменная
    /// `serve(...)`, — единственный способ дать двум независимым потокам увидеть одну и ту же
    /// запись по `requestID`.
    private let activeCalls = MCPActiveCallRegistry()

    /// Защищает пересечение `start()`/`stop()`/`deinit` с фоновым потоком приёма. Короткие
    /// синхронные присваивания без единого `await` внутри критической секции — тот случай,
    /// когда `NSLock` безопасен: анти-паттерн проекта («`NSLock` внутри `async`-функции
    /// переживает точку приостановки») здесь не применим, весь тип синхронный от начала до конца.
    private let stateLock = NSLock()
    private var listenDescriptor: Int32 = -1
    private var boundSocketPath: String?

    /// Полный путь сокета — вычисляется из каталога, а не хранится отдельно: единственный
    /// источник истины один, это `socketDirectoryURL`.
    var socketPath: String {
        socketDirectoryURL.appendingPathComponent(Self.socketFileName).path
    }

    init(socketDirectoryURL: URL, requestHandler: @escaping RequestHandler) {
        self.socketDirectoryURL = socketDirectoryURL
        self.requestHandler = requestHandler
    }

    deinit {
        stopListening()
    }

    /// Поднимает сокет и возвращается сразу же — приём соединений уходит на выделенный поток;
    /// вызывающий (при подключении сервера — главный актор во время старта приложения) не
    /// блокируется дольше самой подготовки каталога и `bind`/`listen`.
    func start() throws {
        try prepareSocketDirectory()
        let path = socketPath

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw ServerError.socketCreationFailed(errno: errno)
        }

        // Устаревший файл сокета от прошлого запуска: `bind` откажет `EADDRINUSE`, если его
        // не снять заранее. Результат `unlink` не проверяется — файла может не быть вовсе,
        // и это не ошибка.
        unlink(path)

        let address = try makeSocketAddress(path: path)
        let bindResult = withUnsafePointer(to: address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let code = errno
            close(descriptor)
            throw ServerError.bindFailed(path: path, errno: code)
        }

        // 0600 — только владелец. Право на сам файл сокета не наследуется от каталога и
        // требует отдельного `chmod`, даже если каталог уже 0700.
        guard chmod(path, 0o600) == 0 else {
            let code = errno
            close(descriptor)
            unlink(path)
            throw ServerError.permissionFailed(path: path, errno: code)
        }

        guard listen(descriptor, SOMAXCONN) == 0 else {
            let code = errno
            close(descriptor)
            unlink(path)
            throw ServerError.listenFailed(errno: code)
        }

        stateLock.lock()
        listenDescriptor = descriptor
        boundSocketPath = path
        stateLock.unlock()

        let acceptThread = Thread { [weak self] in
            self?.acceptLoop(listenDescriptor: descriptor)
        }
        acceptThread.name = "app.kekoso.Kekoso.mcp-socket-accept"
        acceptThread.stackSize = 1 << 20
        acceptThread.start()

        logger.info("mcp socket listening at \(path, privacy: .public)")
    }

    /// Останавливает приём: закрывает слушающий дескриптор (`accept` в фоновом потоке вернёт
    /// ошибку и завершит цикл сам, никакого дополнительного сигнала ему слать не нужно) и
    /// убирает файл сокета. Идемпотентен — повторный вызов на уже остановленном сервере не
    /// падает.
    func stop() {
        stopListening()
    }

    private func stopListening() {
        stateLock.lock()
        let descriptor = listenDescriptor
        let path = boundSocketPath
        listenDescriptor = -1
        boundSocketPath = nil
        stateLock.unlock()

        guard descriptor >= 0 else { return }
        close(descriptor)
        if let path {
            unlink(path)
        }
    }
}

// MARK: - Подготовка каталога

private nonisolated extension MCPSocketServer {
    /// Каталог — `0700`. Сырой `mkdir`, а не `FileManager.createDirectory(...)`: нужен
    /// настоящий POSIX `errno` отказа (в частности `EACCES` недоступного на запись родителя),
    /// а не обёрнутый в `NSError` перевод, за которым причина потерялась бы.
    func prepareSocketDirectory() throws {
        let path = socketDirectoryURL.path
        guard mkdir(path, 0o700) == 0 else {
            let code = errno
            guard code == EEXIST else {
                throw ServerError.directoryUnavailable(path: path, errno: code)
            }
            // Каталог уже существует — не доверяем чужим правам на нём, чиним принудительно.
            chmod(path, 0o700)
            return
        }
    }

    /// Собирает `sockaddr_un`, отвергая путь, который не влезает в `sun_path` целиком, вместо
    /// того чтобы молча обрезать его побайтовым копированием: усечённый путь означал бы, что
    /// сервер слушает не тот сокет, что заявлен наружу, — а это разошлось бы куда тише, чем
    /// явная ошибка здесь и сейчас.
    func makeSocketAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)

        let pathBytes = Array(path.utf8CString) // включает завершающий ноль
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= capacity else {
            throw ServerError.socketPathTooLong(path: path, length: pathBytes.count - 1, limit: capacity - 1)
        }

        withUnsafeMutableBytes(of: &address.sun_path) { rawPointer in
            let base = rawPointer.baseAddress?.assumingMemoryBound(to: CChar.self)
            for (index, byte) in pathBytes.enumerated() {
                base?[index] = byte
            }
        }
        return address
    }
}

// MARK: - Приём соединений

private nonisolated extension MCPSocketServer {
    /// Живёт на выделенном потоке, не на главном акторе и не в кооперативном пуле — см.
    /// doc-комментарий типа. Завершается, когда `stop()` закрывает `listenDescriptor`: `accept`
    /// на закрытом дескрипторе возвращает ошибку, а не блокируется вечно.
    func acceptLoop(listenDescriptor: Int32) {
        while true {
            let clientDescriptor = accept(listenDescriptor, nil, nil)
            guard clientDescriptor >= 0 else {
                if errno == EINTR { continue }
                break
            }

            do {
                try MCPPeerIdentity.verify(fd: clientDescriptor)
            } catch {
                logger.warning(
                    "rejected mcp socket peer: \(String(describing: error), privacy: .public)"
                )
                close(clientDescriptor)
                continue
            }

            let handler = requestHandler
            let connectionLogger = logger
            let registry = activeCalls
            let connectionThread = Thread {
                MCPSocketServer.serve(
                    clientDescriptor: clientDescriptor,
                    requestHandler: handler,
                    logger: connectionLogger,
                    registry: registry
                )
            }
            connectionThread.name = "app.kekoso.Kekoso.mcp-socket-connection"
            connectionThread.stackSize = 1 << 20
            connectionThread.start()
        }
    }
}

// MARK: - Обслуживание одного соединения

private nonisolated extension MCPSocketServer {
    /// Один клиент — один поток и один буфер накопления. Ничего не делится между
    /// соединениями, поэтому кадры одного клиента не могут просочиться в ответ другому, а
    /// несколько соединений сразу обслуживаются независимо (Edge Case 2).
    static func serve(
        clientDescriptor: Int32, requestHandler: RequestHandler, logger: Logger, registry: MCPActiveCallRegistry
    ) {
        defer { close(clientDescriptor) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        // Один замок на всё соединение: кадры прогресса и финальный ответ одного и того же
        // вызова обязаны попасть в `write(2)` по одному целиком, не перемежаясь байтами друг
        // друга — иначе кадрирование на стороне читающего клиента развалится посередине.
        // Соединений много (по одному потоку на клиента), замков тоже по одному на соединение,
        // так что конкурентные вызовы разных клиентов друг друга не видят вовсе.
        let writeLock = NSLock()

        while true {
            let bytesRead = chunk.withUnsafeMutableBytes { rawPointer -> Int in
                read(clientDescriptor, rawPointer.baseAddress, rawPointer.count)
            }
            guard bytesRead > 0 else { return }
            buffer.append(contentsOf: chunk[0..<bytesRead])

            do {
                while let frame = try MCPWireFraming.extractFrame(from: buffer) {
                    buffer = frame.remainder
                    let shouldContinue = handleFrame(
                        frame.payload,
                        clientDescriptor: clientDescriptor,
                        requestHandler: requestHandler,
                        writeLock: writeLock,
                        registry: registry
                    )
                    guard shouldContinue else { return }
                }
            } catch {
                // `frameTooLarge` — заголовок уже соврал про размер тела; продолжать читать
                // с этого клиента дальше не имеет смысла, кадрирование потеряно безвозвратно.
                logger.warning(
                    "closing mcp connection after framing error: \(String(describing: error), privacy: .public)"
                )
                return
            }
        }
    }

    /// Разбирает один входящий кадр (`MCPWireInboundFrame` — запрос или отмена, REV-1).
    /// Возвращает `false`, если соединение обязано закрыться вслед за этим кадром:
    /// рассогласование версии провода (R6) — штатного средства пережить его нет, значит и
    /// читать из этого клиента дальше бессмысленно; так же — нечитаемый кадр и кадр отмены
    /// (тот приходит собственным одноразовым соединением, см. doc-комментарий
    /// `MCPWireCancellation`, и ответа не ждёт).
    static func handleFrame(
        _ payload: Data,
        clientDescriptor: Int32,
        requestHandler: RequestHandler,
        writeLock: NSLock,
        registry: MCPActiveCallRegistry
    ) -> Bool {
        guard let inbound = try? MCPValue.decoder.decode(MCPWireInboundFrame.self, from: payload) else {
            return false
        }

        switch inbound {
        case .cancellation(let cancellation):
            // Версия сверяется и здесь, тем же гейтом, что и у запроса (см. doc-комментарий
            // `MCPWireRequest`) — но кадр отмены не несёт ответа по проводу вовсе (fire-and-
            // forget, см. `MCPWireCancellation`), поэтому рассогласование версии здесь просто
            // не доставляет сигнал дальше, не пытаясь ответить в закрывающееся соединение.
            if (try? MCPWireVersionLogic.validate(requestVersion: cancellation.protocolVersion)) != nil {
                registry.cancel(requestID: cancellation.requestID)
            }
            return false

        case .request(let request):
            do {
                try MCPWireVersionLogic.validate(requestVersion: request.protocolVersion)
            } catch let wireError as MCPWireError {
                writeOutbound(
                    .response(.failure(requestID: request.requestID, wireError)),
                    to: clientDescriptor,
                    lock: writeLock
                )
                return false
            } catch {
                return false
            }

            let response = requestHandler(
                request,
                { progress in
                    // AC5: по requestId, уже отмеченному отменённым, не должно уйти ни байта
                    // дальше — независимо от того, проверяет ли сам обработчик `Task.isCancelled`
                    // (это зона исполнителя, не этого файла, см. план задачи).
                    guard !registry.isCancelled(requestID: request.requestID) else { return }
                    writeOutbound(.progress(progress), to: clientDescriptor, lock: writeLock)
                },
                { cancel in registry.register(requestID: request.requestID, cancel: cancel) }
            )

            let wasCancelled = registry.isCancelled(requestID: request.requestID)
            registry.remove(requestID: request.requestID)
            if !wasCancelled {
                writeOutbound(.response(response), to: clientDescriptor, lock: writeLock)
            }
            return true
        }
    }

    /// Одна попытка дописать кадр целиком, с собственным повтором при `EINTR` и при частичной
    /// записи — тот же приём, что `MCPStdio.writeOnce`, только со счётчиком остатка, а не
    /// одноразовым вызовом: длина ответа заранее неизвестна и `write(2)` вправе отдать меньше.
    /// `lock` держит запись кадра целиком одним куском против записи любого другого кадра
    /// этого же соединения — прогресса или ответа, — начатой из другого потока (обработчик
    /// вправе звать `progress` не с потока приёма, а изнутри своей асинхронной работы).
    static func writeOutbound(_ frame: MCPWireOutboundFrame, to clientDescriptor: Int32, lock: NSLock) {
        guard let payload = try? MCPValue.encoder.encode(frame) else { return }
        let wireFrame = MCPWireFraming.encode(payload)
        lock.lock()
        defer { lock.unlock() }
        wireFrame.withUnsafeBytes { rawPointer in
            guard var pointer = rawPointer.baseAddress else { return }
            var remaining = rawPointer.count
            while remaining > 0 {
                let written = write(clientDescriptor, pointer, remaining)
                if written > 0 {
                    remaining -= written
                    pointer += written
                    continue
                }
                if written < 0, errno == EINTR { continue }
                return
            }
        }
    }
}
