//
//  MCPStdioTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Darwin
import Foundation
import KekosoMCPKit

/// Гоняет `MCPStdoutWriter`/`MCPLineBuffer` через настоящий `Pipe()`, а не подставные
/// дескрипторы. Пакет не линкует хелпер `kekoso-mcp` (там нет тестируемого кода — см.
/// doc-комментарий `MCPStdio.swift`), поэтому весь fd-уровень для теста собирается прямо
/// здесь, точно так же, как это делает `MCPStdio.writeOnce` в самом хелпере.
@Suite("MCPStdio — сериализованная запись stdout и построчное чтение stdin")
struct MCPStdioTests {
    // MARK: - Главный тест задачи

    /// Это тест на конкретный баг официального Swift MCP SDK (issue #252/#263, PR #266):
    /// без сериализации снаружи цикла `EAGAIN` два сообщения больше буфера пайпа Darwin
    /// (~64 КиБ) перемешиваются посреди записи. Кадр здесь заметно больше буфера ровно
    /// затем, чтобы гарантированно потребовать нескольких системных вызовов `write(2)`, —
    /// на кадре меньше буфера баг негде проявиться.
    @Test("Два кадра больше буфера пайпа Darwin не перемешиваются при конкурентной записи")
    func concurrentFramesLargerThanPipeBufferStayIntact() async throws {
        let pipe = Pipe()
        let writer = MCPStdoutWriter(
            attemptWrite: Self.makeAttemptWrite(fileDescriptor: pipe.fileHandleForWriting.fileDescriptor)
        )

        let frameA = Self.makeFrame(marker: "A", payloadSize: 100_000)
        let frameB = Self.makeFrame(marker: "B", payloadSize: 100_000)

        // Читающая сторона обязана дренировать конкурентно с записью: суммарный объём
        // вдвое больше буфера пайпа, и без параллельного чтения вторая запись заблокируется
        // навсегда в ожидании места, которое некому освободить.
        let collector = ReadCollector()
        async let draining: Void = Self.drain(pipe: pipe, into: collector)

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await writer.send(frameA) }
            group.addTask { try await writer.send(frameB) }
            try await group.waitForAll()
        }
        try pipe.fileHandleForWriting.close()
        await draining

        let combined = collector.data
        // Не порядок кадров важен (записи конкурентны, порядок не гарантирован), а то, что
        // каждый из них дошёл целиком и подряд — перемешанные байты не сложились бы ни
        // в одну из двух допустимых склеек.
        #expect(combined == frameA + frameB || combined == frameB + frameA)
    }

    // MARK: - R3: в stdout только валидные MCP-сообщения

    @Test("Писатель не добавляет и не теряет ни байта сверх переданного кадра")
    func writerPassesFrameBytesUnchanged() async throws {
        let pipe = Pipe()
        let writer = MCPStdoutWriter(
            attemptWrite: Self.makeAttemptWrite(fileDescriptor: pipe.fileHandleForWriting.fileDescriptor)
        )
        let frame = Self.makeFrame(marker: "X", payloadSize: 64)

        let collector = ReadCollector()
        async let draining: Void = Self.drain(pipe: pipe, into: collector)

        try await writer.send(frame)
        try pipe.fileHandleForWriting.close()
        await draining

        #expect(collector.data == frame)
    }

    // MARK: - Частичная строка на границе чтения

    @Test("Строка, пришедшая по кускам, склеивается в одну")
    func partialLineAcrossChunksReassembles() {
        var buffer = MCPLineBuffer()
        let line = #"{"jsonrpc":"2.0","method":"notifications/cancelled"}"#

        let firstChunk = Data(line.prefix(10).utf8)
        let secondChunk = Data(line.dropFirst(10).utf8)
        let terminator = Data("\n".utf8)

        #expect(buffer.append(firstChunk).isEmpty)
        #expect(buffer.append(secondChunk).isEmpty)
        #expect(buffer.append(terminator) == [line])
    }

    // MARK: - Несколько строк одним куском

    @Test("Несколько строк, пришедших одним куском, разбираются как несколько")
    func multipleLinesInOneChunkParseSeparately() {
        var buffer = MCPLineBuffer()
        let chunk = Data("first\nsecond\nthird".utf8)

        // "third" без завершающего \n остаётся в буфере — это не третья строка ещё.
        #expect(buffer.append(chunk) == ["first", "second"])
        #expect(buffer.append(Data("\n".utf8)) == ["third"])
    }

    // MARK: - Закрытый stdin

    @Test("Пустой кусок (конец потока) не производит ни одной строки-мусора")
    func emptyChunkAtEndOfStreamProducesNoGarbage() {
        var buffer = MCPLineBuffer()

        #expect(buffer.append(Data()).isEmpty)

        // Недописанный хвост без разделителя не флашится в строку на конце потока —
        // он просто остаётся невостребованным, а не подменяется обрывком выдачи.
        #expect(buffer.append(Data("incomplete".utf8)).isEmpty)
        #expect(buffer.append(Data()).isEmpty)
    }

    // MARK: - Помощники теста

    private static func makeFrame(marker: String, payloadSize: Int) -> Data {
        let payload = String(repeating: marker, count: payloadSize)
        let json = "{\"jsonrpc\":\"2.0\",\"id\":\"\(marker)\",\"result\":\"\(payload)\"}\n"
        return Data(json.utf8)
    }

    /// Та же самая петля повтора при неполной записи, что и в `MCPStdio.writeOnce` хелпера —
    /// тест обязан упражнять ровно тот код пути, который увидит реальный процесс.
    private static func makeAttemptWrite(fileDescriptor: Int32) -> MCPStdoutWriter.WriteAttempt {
        { buffer in
            guard let base = buffer.baseAddress, !buffer.isEmpty else { return 0 }
            while true {
                let result = write(fileDescriptor, base, buffer.count)
                if result >= 0 { return result }
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    private static func drain(pipe: Pipe, into collector: ReadCollector) async {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                let handle = pipe.fileHandleForReading
                while true {
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { break }
                    collector.append(chunk)
                }
                continuation.resume()
            }
            thread.name = "MCPStdioTests.drain"
            thread.start()
        }
    }
}

/// Накопитель прочитанных байт, безопасный между потоком чтения и async-тестом.
private final class ReadCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ chunk: Data) {
        lock.lock()
        storage.append(chunk)
        lock.unlock()
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
