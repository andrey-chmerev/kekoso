//
//  MCPViewLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation

@Suite("MCPViewLogic — раздел MCP")
struct MCPViewLogicTests {
    @Test("С доступным YouTube — 31 строк, имена совпадают с каталогом")
    func rowsWithYouTubeMatchCatalogue() {
        let rows = MCPViewLogic.rows(youTubeAvailable: true)
        #expect(rows.count == 31)
        #expect(rows.map(\.id).contains("transcribe_url"))
    }

    @Test("Без YouTube — 30 строки, transcribe_url пропадает")
    func rowsWithoutYouTubeDropTranscribeURL() {
        let rows = MCPViewLogic.rows(youTubeAvailable: false)
        #expect(rows.count == 30)
        #expect(!rows.map(\.id).contains("transcribe_url"))
    }

    @Test("пояснение к доступу к истории переводится, а не остаётся английским", arguments: AppLanguage.allCases)
    func historyAccessExplanationIsTranslated(language: AppLanguage) {
        // Ключ строки — сам её английский текст, и одна лишняя запятая в исходнике оставила бы
        // человека с непереведённой строкой, о которой никто бы не узнал: перевод в каталоге
        // просто перестал бы находиться.
        let translated = Localized.text(MCPViewLogic.historyAccessExplanation, language: language)
        #expect(!translated.isEmpty)
        if language != .english {
            #expect(translated != MCPViewLogic.historyAccessExplanationText, "\(language) остался английским")
        }
    }

    @Test("Удаление голоса тоже требует подтверждения")
    func destructiveRowsAreExactlyRemoveTools() {
        let rows = MCPViewLogic.rows(youTubeAvailable: true)
        let destructiveNames = Set(rows.filter(\.isDestructive).map(\.id))
        #expect(destructiveNames == ["vocabulary_remove", "model_remove", "profile_remove", "speaker_forget"])
        #expect(MCPViewLogic.destructiveCount(in: rows) == 4)
    }

    @Test("Ни одна строка не приходит с пустым описанием")
    func rowsCarryNonEmptyDescriptions() {
        let rows = MCPViewLogic.rows(youTubeAvailable: true)
        #expect(rows.allSatisfy { !$0.description.isEmpty })
    }

    @Test("Пояснение у переключателя называет и агента, и то, что Kekoso ничего не отправляет")
    func toggleExplanationNamesAgentAndSilence() {
        let text = MCPViewLogic.toggleExplanationText
        #expect(text.contains("agent"))
        #expect(text.contains("Kekoso itself sends nothing"))
    }

    @Test("Постоянная строка о данных называет сторонний клиент и его сетевой доступ")
    func dataDisclosureNamesThirdPartyNetworkAccess() {
        let text = MCPViewLogic.dataDisclosureText
        #expect(text.contains("MCP client"))
        #expect(text.contains("network"))
        #expect(text.contains("Kekoso doesn't send your data anywhere on its own"))
    }
}

// MARK: - Страж: раздел MCP не содержит #if SETAPP (Setapp снят с рассмотрения)

/// Setapp как канал распространения снят с рассмотрения (см. `.claude` memory
/// `setapp-not-a-distributor.md`), и раздел MCP — новый код, у которого не должно появляться
/// собственного `#if SETAPP`: единственный такой шов в проекте — `YouTubeAvailability`, и
/// плодить второй в разделе MCP значило бы держать в уме канал, на правила которого больше не
/// оглядываемся.
@Suite("Страж: раздел MCP без #if SETAPP")
struct MCPViewSetappGuardTests {
    @Test("MCPView.swift не содержит #if SETAPP")
    func mcpViewHasNoSetappCondition() throws {
        let contents = try String(contentsOf: Self.shellSourcesDirectory().appendingPathComponent("MCPView.swift"),
                                   encoding: .utf8)
        #expect(!contents.contains("#if SETAPP"))
    }

    @Test("MCPViewLogic.swift не содержит #if SETAPP")
    func mcpViewLogicHasNoSetappCondition() throws {
        let contents = try String(
            contentsOf: Self.shellSourcesDirectory().appendingPathComponent("MCPViewLogic.swift"),
            encoding: .utf8
        )
        #expect(!contents.contains("#if SETAPP"))
    }

    /// Каталог `Shell` — считается от `#filePath` этого тестового файла (тот же приём, что
    /// `appSourcesDirectory()` в `YouTubeAudioSourceTests`), а не от бандла: источник истины —
    /// файлы на диске.
    private static func shellSourcesDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Kekoso")
            .appendingPathComponent("Shell")
    }
}
