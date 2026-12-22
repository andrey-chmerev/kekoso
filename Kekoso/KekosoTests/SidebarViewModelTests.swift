//
//  SidebarViewModelTests.swift
//  KekosoTests
//

import AppKit
import Testing
@testable import Kekoso

@Suite("Главное окно и ссылки автора (SidebarSection / AuthorProfile)")
struct SidebarViewModelTests {
    // MARK: - Разделы

    @Test("В сайдбаре двенадцать разделов")
    func sidebarListHasTwelveSections() {
        // Recordings стоит рядом с Transcribe намеренно: оба про расшифровку чего-то готового,
        // в отличие от диктовки, и разносить их по краям списка значило бы прятать второе.
        #expect(SidebarSection.allCases == [
            .home, .startAI, .transcribe, .recordings, .vocabulary, .mcp, .integrations, .modes,
            .configuration, .modelsLibrary, .history, .support
        ])
    }

    @Test("Support — последняя строка списка (R1, AC1)")
    func supportIsTheLastListedSection() {
        // Проверяется именно «последний», а не индекс: список ещё вырастет, и тест обязан
        // ловить раздел, вставленный после поддержки, а не молча пропускать его.
        #expect(SidebarSection.allCases.last == .support)
        #expect(SidebarSection.support.title == "Support")
        #expect(SidebarSection.support.systemImage == "lifepreserver")
        #expect(!SidebarSection.support.isPlaceholder)
    }

    @Test("Все рабочие разделы видны в списке")
    func workingSectionsMatchTheIteration() {
        #expect(
            SidebarSection.working == [
                .home, .startAI, .transcribe, .recordings, .vocabulary, .mcp, .integrations, .modes,
                .configuration, .modelsLibrary, .history, .support
            ]
        )
    }

    @Test("Начать с ИИ стоит между Home и Transcribe")
    func startAIIsSecond() {
        let homeIndex = SidebarSection.allCases.firstIndex(of: .home)
        let transcribeIndex = SidebarSection.allCases.firstIndex(of: .transcribe)

        #expect(SidebarSection.allCases.firstIndex(of: .startAI) == homeIndex.map { $0 + 1 })
        #expect(transcribeIndex == homeIndex.map { $0 + 2 })
    }

    @Test("Transcribe не заглушка — раздел уже принимает файлы (R2)")
    func transcribeIsNotAPlaceholder() {
        #expect(!SidebarSection.transcribe.isPlaceholder)
    }

    @Test("заглушек не осталось — MCP собран и включён (R22)")
    func placeholderSectionsAreMarked() {
        #expect(!SidebarSection.mcp.isPlaceholder)
        #expect(SidebarSection.allCases.filter(\.isPlaceholder).isEmpty)
    }

    @Test("раздела Sound в сайдбаре нет — звук живёт секцией внутри Configuration")
    func soundSectionIsGone() {
        #expect(SidebarSection.allCases.allSatisfy { $0.rawValue != "sound" })
    }

    @Test("MCP стоит сразу после Vocabulary")
    func mcpFollowsVocabulary() {
        let vocabularyIndex = SidebarSection.allCases.firstIndex(of: .vocabulary)
        let mcpIndex = SidebarSection.allCases.firstIndex(of: .mcp)

        #expect(mcpIndex == vocabularyIndex.map { $0 + 1 })
        #expect(SidebarSection.allCases.contains(.modes))
    }

    @Test("Vocabulary больше не заглушка — у раздела есть настоящий экран (R11)")
    func vocabularyIsNotAPlaceholder() {
        #expect(!SidebarSection.vocabulary.isPlaceholder)
    }

    @Test("History не заглушка — она страховка при неудачной вставке")
    func historyIsNotAPlaceholder() {
        #expect(!SidebarSection.history.isPlaceholder)
    }

    @Test("у каждого раздела есть название и иконка")
    func everySectionIsPresentable() {
        for section in SidebarSection.allCases {
            #expect(!section.title.isEmpty)
            #expect(!section.systemImage.isEmpty)
        }
    }

    @Test("Портрет автора доступен из ресурсов приложения в разрешении для Retina")
    func authorPortrait() throws {
        let portrait = try #require(NSImage(named: "AuthorPortrait"))
        #expect(portrait.representations.contains { $0.pixelsWide >= 80 && $0.pixelsHigh >= 80 })
    }

    @Test("Ссылки автора ведут в публичные профили без параметров отслеживания")
    func authorLinks() {
        #expect(AuthorProfile.allCases.map { $0.url.absoluteString } == [
            "https://github.com/andrey-chmerev",
            "https://www.youtube.com/@andrey.chmerev",
            "https://x.com/a_chmerev"
        ])
    }
}
