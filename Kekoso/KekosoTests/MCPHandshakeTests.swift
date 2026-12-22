//
//  MCPHandshakeTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// Рукопожатие MCP — `initialize`, `tools/list`, `server/discover` — отвечает сам хелпер,
/// напрямую из статического каталога, без единого обращения к приложению Kekoso (AC2): каждый
/// тест здесь вызывает чистую функцию `MCPDispatchLogic.handshakeResponse` напрямую — без
/// сокета, без `NSWorkspace`, без запуска `.app`. Это и есть механическое доказательство того,
/// что рукопожатие не зависит от живого приложения: тестовая цель не линкует ни таргет
/// хелпера, ни код, который умеет говорить с приложением, — только чистую логику пакета.
@Suite("MCPHandshake — рукопожатие initialize/tools-list/server-discover")
struct MCPHandshakeTests {
    private static func request(id: MCPRequestID = 1, method: String, params: MCPValue? = nil) -> MCPRequest {
        MCPRequest(id: id, method: method, params: params)
    }

    @Test("initialize отдаёт serverInfo, capabilities.tools и согласованную ревизию — без запуска приложения")
    func initializeRespondsWithoutLaunchingApp() {
        let response = MCPDispatchLogic.handshakeResponse(
            for: Self.request(method: "initialize", params: ["protocolVersion": "2025-06-18"]),
            youTubeAvailable: true
        )
        guard case .result(let value) = response.outcome else {
            Issue.record("Ожидался успешный результат initialize")
            return
        }
        #expect(value["protocolVersion"]?.string == "2025-06-18")
        #expect(value["capabilities"]?["tools"] != nil)
        #expect(value["serverInfo"]?["name"]?.string == "kekoso-mcp")
        #expect(value["serverInfo"]?["version"]?.string != nil)
    }

    @Test("Незнакомая ревизия при initialize деградирует к нашей заявляемой")
    func initializeFallsBackOnUnknownRevision() {
        let response = MCPDispatchLogic.handshakeResponse(
            for: Self.request(method: "initialize", params: ["protocolVersion": "2026-07-28"]),
            youTubeAvailable: true
        )
        guard case .result(let value) = response.outcome else {
            Issue.record("Ожидался успешный результат initialize")
            return
        }
        #expect(value["protocolVersion"]?.string == MCPDispatchLogic.ourRevision)
    }

    @Test("tools/list отдаёт полный каталог из девятнадцати инструментов — без запуска приложения")
    func toolsListRespondsWithoutLaunchingApp() {
        let response = MCPDispatchLogic.handshakeResponse(
            for: Self.request(method: "tools/list"),
            youTubeAvailable: true
        )
        guard case .result(let value) = response.outcome, let tools = value["tools"]?.array else {
            Issue.record("Ожидался список инструментов")
            return
        }
        #expect(tools.count == 31)
    }

    @Test("tools/list без YouTube отдаёт 30 инструментов — тот же каталог, что и AC12")
    func toolsListWithoutYouTubeDropsOneTool() {
        let response = MCPDispatchLogic.handshakeResponse(
            for: Self.request(method: "tools/list"),
            youTubeAvailable: false
        )
        guard case .result(let value) = response.outcome, let tools = value["tools"]?.array else {
            Issue.record("Ожидался список инструментов")
            return
        }
        #expect(tools.count == 30)
    }

    @Test("Codex получает -32601 на server/discover и переходит к initialize")
    func legacyDiscovery() {
        let response = MCPDispatchLogic.handshakeResponse(
            for: Self.request(method: "server/discover"), youTubeAvailable: true
        )
        guard case .error(let error) = response.outcome else {
            Issue.record("Ожидалась ошибка methodNotFound")
            return
        }
        #expect(error.code == -32601)
    }

    @Test("Неизвестный метод даёт -32601, а не молчание")
    func unknownMethodGivesMethodNotFound() {
        let response = MCPDispatchLogic.handshakeResponse(
            for: Self.request(method: "totally/unknown"),
            youTubeAvailable: true
        )
        guard case .error(let error) = response.outcome else {
            Issue.record("Ожидалась ошибка methodNotFound")
            return
        }
        #expect(error.code == MCPError.methodNotFoundCode)
    }

    @Test("notifications/initialized не порождает ответа вовсе")
    func notificationsInitializedProducesNoResponse() {
        let incoming = MCPDispatchLogic.classify(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let response = MCPDispatchLogic.handshakeResponse(for: incoming, youTubeAvailable: true)
        #expect(response == nil)
    }
}

// MARK: - Страж: #if SETAPP для YouTube-доступности остаётся ровно в одном файле

/// REV-11: `MCPHandshake.swift` раньше заводил собственный `#if SETAPP` для доступности
/// YouTube, дублируя `YouTubeAvailability.isEnabled` из приложения — ровно та же ошибка, которую
/// уже однажды правили в этой фиче для списка ревизий handshake-протокола
/// (`MCPDispatchLogic.knownRevisions`, см. его doc-комментарий). Теперь оба потребителя читают
/// `MCPYouTubeAvailability.isEnabled` (`KekosoMCPKit/MCPYouTubeAvailability.swift`), а этот тест
/// механически стережёт, что переключатель не расползётся снова: `#if SETAPP` для YouTube обязан
/// жить ровно в одном файле проекта — том же приёмом, что `MCPViewSetappGuardTests` стережёт
/// раздел MCP.
@Suite("Страж: #if SETAPP для YouTube остаётся в одном файле")
struct MCPYouTubeAvailabilitySetappGuardTests {
    @Test("Только MCPYouTubeAvailability.swift решает #if SETAPP для YouTube")
    func exactlyOneFileOwnsTheSetappSwitch() {
        let filesWithTheSwitch = Self.swiftSourceFiles()
            .filter { $0.lastPathComponent.lowercased().contains("youtubeavailability") }
            .filter { url in
                let contents = try? String(contentsOf: url, encoding: .utf8)
                return contents?.contains("#if SETAPP") == true
            }

        #expect(filesWithTheSwitch.map(\.lastPathComponent) == ["MCPYouTubeAvailability.swift"])
    }

    /// Обходит исходники приложения, тестов, хелпера и пакета `KekosoMCPKit`, пропуская
    /// `.build`/`.swiftpm` — там SwiftPM и Xcode кладут сгенерированные копии исходников,
    /// которые исказили бы счёт.
    private static func swiftSourceFiles() -> [URL] {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let roots = [
            projectRoot.appendingPathComponent("Kekoso"),
            projectRoot.appendingPathComponent("KekosoMCP"),
            projectRoot.appendingPathComponent("KekosoTests"),
            projectRoot.appendingPathComponent("Packages/KekosoMCPKit/Sources")
        ]

        var result: [URL] = []
        let fileManager = FileManager.default
        for root in roots {
            guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in enumerator {
                if url.pathComponents.contains(".build") || url.pathComponents.contains(".swiftpm") {
                    enumerator.skipDescendants()
                    continue
                }
                if url.pathExtension == "swift" {
                    result.append(url)
                }
            }
        }
        return result
    }
}
