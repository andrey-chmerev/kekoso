//
//  MCPToolCatalogueTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// Каталог инструментов — единственный источник правды об исходящих каналах MCP-контура
/// (R18). Сьют не столько проверяет содержимое описаний (это дело ревью, не теста), сколько
/// закрепляет механически проверяемые границы: сколько инструментов есть, кто из них
/// разрушающий, кто — только читает, и что при отсутствии YouTube один инструмент пропадает,
/// а не превращается в бесполезную заглушку.
@Suite("MCPToolCatalogue — каталог инструментов MCP")
struct MCPToolCatalogueTests {
    // 31 имя. Каждый дополнительный инструмент — это новый исходящий канал, который обязан
    // быть замечен осознанно, а не проскочить незамеченным вместе с рефакторингом каталога.
    private static let expectedNames: Set<String> = [
        "transcribe_file",
        "transcribe_url",
        "history_list",
        "transcripts_list",
        "recordings_list",
        "recording_get",
        "vocabulary_list",
        "vocabulary_add",
        "vocabulary_remove",
        "models_list",
        "model_install",
        "model_remove",
        "profiles_list", "profile_save", "profiles_configure", "profile_remove",
        "integrations_list", "integration_check", "integration_configure",
        "speakers_list", "speakers_analyze", "speaker_assign", "speaker_forget",
        "kekoso_guide", "capabilities_get", "settings_get", "settings_update",
        "setup_diagnose", "setup_preview", "setup_apply", "setup_rollback"
    ]

    @Test("С доступным YouTube — ровно 31 инструмент, имена совпадают с ожидаемыми")
    func fullCatalogueHasExactlyThirtyOneExpectedTools() {
        let tools = MCPToolCatalogue.tools(youTubeAvailable: true)
        let names = Set(tools.map(\.name))
        #expect(tools.count == 31)
        #expect(names == Self.expectedNames)
    }

    @Test("Без YouTube — 30 инструмента, transcribe_url отсутствует (AC12)")
    func withoutYouTubeDropsTranscribeURL() {
        let tools = MCPToolCatalogue.tools(youTubeAvailable: false)
        let names = Set(tools.map(\.name))
        #expect(tools.count == 30)
        #expect(!names.contains("transcribe_url"))
        #expect(names == Self.expectedNames.subtracting(["transcribe_url"]))
    }

    @Test("Разрушающие инструменты требуют подтверждения человека")
    func destructiveToolsRequireUserInteraction() {
        let tools = MCPToolCatalogue.tools(youTubeAvailable: true)
        for name in ["vocabulary_remove", "model_remove", "profile_remove", "speaker_forget"] {
            let tool = try? #require(tools.first { $0.name == name })
            #expect(tool?.annotations.destructiveHint == true)
            #expect(tool?.requiresUserInteraction == true)
        }
    }

    @Test("Инструменты чтения помечены readOnlyHint")
    func readOnlyToolsAreMarked() {
        let tools = MCPToolCatalogue.tools(youTubeAvailable: true)
        for name in [
            "vocabulary_list", "models_list", "profiles_list", "integrations_list", "integration_check",
            "history_list", "transcripts_list", "recordings_list", "recording_get"
        ] {
            let tool = try? #require(tools.first { $0.name == name })
            #expect(tool?.annotations.readOnlyHint == true)
        }
    }

    @Test("Каждая inputSchema — валидный объект JSON Schema, закрытый additionalProperties: false")
    func everyInputSchemaIsClosedObject() throws {
        let tools = MCPToolCatalogue.tools(youTubeAvailable: true)
        for tool in tools {
            let data = try MCPValue.encoder.encode(tool.inputSchema)
            let value = try MCPValue.decoder.decode(MCPValue.self, from: data)
            #expect(value["type"]?.string == "object", "\(tool.name): type должен быть object")
            #expect(value["properties"]?.object != nil, "\(tool.name): нужен properties")
            #expect(value["additionalProperties"]?.bool == false, "\(tool.name): схема должна быть закрыта")
        }
    }

    @Test("Каждый инструмент несёт непустое описание для агента")
    func everyToolHasDescription() {
        let tools = MCPToolCatalogue.tools(youTubeAvailable: true)
        for tool in tools {
            #expect(!tool.description.isEmpty, "\(tool.name): описание не должно быть пустым")
        }
    }

    @Test("У transcribe_file путь описан как абсолютный")
    func transcribeFilePathIsDescribedAsAbsolute() throws {
        let tool = try #require(
            MCPToolCatalogue.tools(youTubeAvailable: true).first { $0.name == "transcribe_file" }
        )
        let data = try MCPValue.encoder.encode(tool.inputSchema)
        let value = try MCPValue.decoder.decode(MCPValue.self, from: data)
        let pathDescription = value["properties"]?["path"]?["description"]?.string ?? ""
        #expect(pathDescription.localizedCaseInsensitiveContains("absolute"))
    }

    @Test("language — свободный код языка, а не список из трёх, и описание называет формат")
    func languageIsAFreeIsoCode() throws {
        let tool = try #require(
            MCPToolCatalogue.tools(youTubeAvailable: true).first { $0.name == "transcribe_file" }
        )
        let data = try MCPValue.encoder.encode(tool.inputSchema)
        let value = try MCPValue.decoder.decode(MCPValue.self, from: data)
        let language = try #require(value["properties"]?["language"])

        // Перечисления быть не должно: пакет не видит каталога языков приложения, и любой
        // список здесь отстал бы от движка (см. doc-комментарий `languageHintDescription`).
        #expect(language["enum"] == nil)
        #expect(language["type"]?.string == "string")
        #expect(language["description"]?.string?.contains("ISO 639-1") == true)
    }
}
