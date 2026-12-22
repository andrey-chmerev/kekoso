//
//  MCPHelperProcessTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// Единственный тест во всём наборе, который запускает **настоящий бинарник** `kekoso-mcp`
/// и разговаривает с ним по stdio, как это делает Claude Code.
///
/// Он существует потому, что его отсутствие уже стоило работающей функции. Цель `KekosoTests`
/// не линкует таргет `KekosoMCP`, поэтому все его части проверялись порознь чистой логикой
/// пакета — и все проверки были зелёными в тот момент, когда `main.swift` печатал баннер
/// и выходил, не прочитав из stdin ни строки. Ни сборка, ни линтер, ни 2035 тестов этого
/// не видели: собрать части в процесс не поручили ни одной задаче плана, а проверять было
/// нечем. Отсюда правило, которое этот файл воплощает: у процесса, который мы поставляем,
/// должна быть хотя бы одна проверка, запускающая его целиком.
///
/// **Приложение при этом не поднимается.** Проверяется ровно рукопожатие, на которое хелпер
/// обязан отвечать сам (AC2) — ни один запрос здесь не доходит до сокета, и `Kekoso.app`
/// от прогона тестов не запускается.
///
/// **Тест не измеряет время.** stdin закрывается сразу после записи запросов, и хелпер,
/// дочитав поток, штатно завершается сам — `readDataToEndOfFile()` возвращается по закрытию
/// stdout процессом, а не по таймеру. `.timeLimit` здесь — страховка от зависания, а не
/// проверяемое свойство.
@Suite("MCPHelperProcess — настоящий бинарник kekoso-mcp отвечает по stdio")
struct MCPHelperProcessTests {

    /// Хелпер лежит рядом с исполняемым файлом приложения — туда его кладёт фаза Copy Files
    /// таргета `Kekoso`. Тестовый бандл загружен в это же приложение (`TEST_HOST`), поэтому
    /// `Bundle.main` здесь — само `Kekoso.app`.
    private static var helperURL: URL? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let url = executable.deletingLastPathComponent().appendingPathComponent("kekoso-mcp")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Гоняет строки через процесс и отдаёт его stdout построчно.
    private static func exchange(_ requests: [String]) throws -> [[String: MCPValue]] {
        let helperURL = try #require(Self.helperURL, "kekoso-mcp не найден рядом с Kekoso — сломана фаза Copy Files")

        let process = Process()
        process.executableURL = helperURL
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        // stderr хелпера — его баннер и диагностика; в разборе ответов ему не место.
        process.standardError = FileHandle.nullDevice
        try process.run()

        input.fileHandleForWriting.write(Data(requests.map { $0 + "\n" }.joined().utf8))
        try input.fileHandleForWriting.close()

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return (String(bytes: data, encoding: .utf8) ?? "")
            .split(separator: "\n")
            .compactMap { line in
                guard let lineData = line.data(using: .utf8),
                      let value = try? MCPValue.decoder.decode(MCPValue.self, from: lineData),
                      case .object(let fields) = value else { return nil }
                return fields
            }
    }

    @Test("процесс отвечает на initialize и tools/list — то самое, чего не делала заглушка",
          .timeLimit(.minutes(1)))
    func handshakeOverRealProcess() throws {
        let frames = try Self.exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","#
                + #""capabilities":{},"clientInfo":{"name":"KekosoTests","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        ])

        // Ровно два ответа: на уведомление JSON-RPC не отвечает — лишний кадр здесь означал бы,
        // что хелпер отвечает на то, на что отвечать не должен.
        #expect(frames.count == 2)

        let initialize = try #require(frames.first { $0["id"] == .int(1) })
        let result = try #require(initialize["result"])
        #expect(result["serverInfo"]?["name"]?.string == "kekoso-mcp")
        // Запрошенная ревизия известна серверу, поэтому обязана вернуться как есть —
        // деградация к своей случается только на незнакомой (см. `MCPDispatchLogic.negotiate`).
        #expect(result["protocolVersion"]?.string == "2025-06-18")

        let toolsList = try #require(frames.first { $0["id"] == .int(2) })
        let tools = try #require(toolsList["result"]?["tools"]?.array)
        #expect(tools.count == MCPToolCatalogue.tools(youTubeAvailable: MCPYouTubeAvailability.isEnabled).count)
    }

    @Test("испорченная строка не роняет процесс — он отвечает и продолжает работать",
          .timeLimit(.minutes(1)))
    func malformedLineDoesNotKillTheProcess() throws {
        let frames = try Self.exchange([
            "{это не json",
            #"{"jsonrpc":"2.0","id":9,"method":"tools/list"}"#
        ])

        #expect(frames.count == 2)
        #expect(frames[0]["id"] == .null)
        #expect(frames[0]["error"]?["code"]?.int == MCPError.parseErrorCode)
        // Главное здесь — второй кадр: он доказывает, что цикл пережил кривую строку.
        #expect(frames[1]["id"] == .int(9))
        #expect(frames[1]["result"]?["tools"]?.array != nil)
    }
}
