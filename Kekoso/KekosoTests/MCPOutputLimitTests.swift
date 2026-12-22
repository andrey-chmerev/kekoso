//
//  MCPOutputLimitTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// `MCPOutputLimit` не даёт часовой расшифровке пропасть молча за спиной агента — см.
/// doc-комментарий типа про `MAX_MCP_OUTPUT_TOKENS` клиента Claude Code.
@Suite("MCPOutputLimit — длинная расшифровка не теряется молча")
struct MCPOutputLimitTests {
    @Test("Текст в пределах потолка проходит целиком, без пометки об усечении")
    func shortTextPassesThrough() {
        let shaped = MCPOutputLimit.shape(text: "привет", transcriptPath: "/tmp/t.txt")
        #expect(shaped.text == "привет")
        #expect(shaped.structuredContent == nil)
    }

    @Test("Часовая расшифровка не обрезается молча: пометка и путь к файлу присутствуют")
    func longTranscriptIsMarkedTruncatedWithPath() {
        let longText = String(repeating: "a", count: MCPOutputLimit.maxCharacters + 1000)
        let shaped = MCPOutputLimit.shape(text: longText, transcriptPath: "/tmp/file-transcripts.jsonl")

        #expect(shaped.text.count < longText.count)
        #expect(shaped.text.contains("TRUNCATED"))
        #expect(shaped.text.contains("/tmp/file-transcripts.jsonl"))
        #expect(shaped.structuredContent?["truncated"]?.bool == true)
        #expect(shaped.structuredContent?["transcriptPath"]?.string == "/tmp/file-transcripts.jsonl")
        #expect(shaped.structuredContent?["originalLength"]?.int == longText.count)
    }

    @Test("Потолок не превышает документированный клиентом максимум 500 000 символов")
    func ceilingDoesNotExceedDocumentedMaximum() {
        #expect(MCPOutputLimit.maxCharacters <= 500_000)
    }

    @Test("Усечение режет по границе символа: составная эмодзи-графема не рвётся")
    func truncationRespectsGraphemeBoundaries() {
        // Семья — одна графема (Character) для Swift, но семь юникод-скаляров и заметно больше
        // байт UTF-8. Она стоит ровно на границе потолка: если бы отсечение считало скаляры
        // или байты вместо `Character`, эта графема оказалась бы располовинена.
        let family = "👨‍👩‍👧‍👦"
        let filler = String(repeating: "x", count: MCPOutputLimit.maxCharacters - 1)
        let longText = filler + family + "tail-that-pushes-past-the-ceiling"
        let expectedHead = String(longText.prefix(MCPOutputLimit.maxCharacters))

        let shaped = MCPOutputLimit.shape(text: longText, transcriptPath: nil)

        #expect(expectedHead.count == MCPOutputLimit.maxCharacters)
        #expect(expectedHead.hasSuffix(family))
        #expect(shaped.text.hasPrefix(expectedHead))
    }

    @Test("Текст ровно на границе потолка не помечается усечённым")
    func textExactlyAtCeilingIsNotTruncated() {
        let exactText = String(repeating: "a", count: MCPOutputLimit.maxCharacters)
        let shaped = MCPOutputLimit.shape(text: exactText, transcriptPath: "/tmp/x.txt")

        #expect(shaped.text == exactText)
        #expect(shaped.structuredContent == nil)
    }

    @Test("Без пути к файлу пометка об усечении всё равно честная, а не тихая обрезка")
    func longTextWithoutPathStillMarksTruncation() {
        let longText = String(repeating: "b", count: MCPOutputLimit.maxCharacters + 1)
        let shaped = MCPOutputLimit.shape(text: longText, transcriptPath: nil)

        #expect(shaped.text.contains("TRUNCATED"))
        #expect(shaped.structuredContent?["truncated"]?.bool == true)
        #expect(shaped.structuredContent?["transcriptPath"] == nil)
    }

    @Test("Пустой текст обрабатывается без падения и без ложной пометки")
    func emptyTextIsHandled() {
        let shaped = MCPOutputLimit.shape(text: "", transcriptPath: nil)

        #expect(shaped.text == "")
        #expect(shaped.structuredContent == nil)
    }
}
