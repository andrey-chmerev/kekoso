//
//  MCPToolModelTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

@Suite("MCPTool — модель инструмента и его схема")
struct MCPToolModelTests {
    // Буква спецификации (schema/2026-07-28/schema.ts): у destructiveHint и openWorldHint
    // умолчание — true. Инструмент, забывший объявить аннотацию, обязан выглядеть как
    // разрушающий и работающий с внешним миром — ошибка в эту сторону безопасна (клиент
    // на всякий случай переспросит), обратная (тихо счесть неизвестное безопасным) — нет.
    @Test("Умолчания аннотаций — спецификации, а не Swift")
    func annotationDefaultsMatchSpec() {
        let annotations = MCPToolAnnotations()
        #expect(annotations.destructiveHint == true)
        #expect(annotations.openWorldHint == true)
        #expect(annotations.readOnlyHint == false)
        #expect(annotations.idempotentHint == false)
    }

    private func makeTool() -> MCPTool {
        MCPTool(
            name: "transcribe_file",
            description: "Transcribe an audio file into text using the local ASR engine.",
            inputSchema: .object(
                properties: ["path": .primitive("string", description: "Absolute path to the audio file")],
                required: ["path"]
            ),
            outputSchema: .object(properties: ["text": .primitive("string")]),
            annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, openWorldHint: false),
            requiresUserInteraction: true
        )
    }

    @Test("Схема объекта закрыта по умолчанию: additionalProperties — false")
    func objectSchemaIsClosedByDefault() throws {
        let data = try MCPValue.encoder.encode(makeTool().inputSchema)
        let json = try #require(String(bytes: data, encoding: .utf8))
        #expect(json.contains(#""additionalProperties":false"#))
        #expect(json.contains(#""required":["path"]"#))
    }

    @Test("requiresUserInteraction уезжает в _meta, а не в корень инструмента")
    func requiresUserInteractionGoesToMeta() throws {
        let data = try MCPValue.encoder.encode(makeTool())
        let json = try #require(String(bytes: data, encoding: .utf8))
        #expect(json.contains(#""_meta":{"anthropic/requiresUserInteraction":true}"#))
        #expect(!json.contains(#""requiresUserInteraction":true"#))

        let decoded = try MCPValue.decoder.decode(MCPValue.self, from: data)
        #expect(decoded["requiresUserInteraction"] == nil)
        #expect(decoded["_meta"]?["anthropic/requiresUserInteraction"]?.bool == true)
    }

    @Test("Инструмент переживает круговой прогон через MCPValue")
    func toolRoundTrips() throws {
        let tool = makeTool()
        let data = try MCPValue.encoder.encode(tool)
        let value = try MCPValue.decoder.decode(MCPValue.self, from: data)

        #expect(value["name"]?.string == "transcribe_file")
        #expect(value["inputSchema"]?["type"]?.string == "object")
        #expect(value["outputSchema"]?["properties"]?["text"]?["type"]?.string == "string")
        #expect(value["annotations"]?["readOnlyHint"]?.bool == true)
        #expect(value["annotations"]?["destructiveHint"]?.bool == false)
    }
}
