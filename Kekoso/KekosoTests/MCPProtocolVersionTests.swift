//
//  MCPProtocolVersionTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import KekosoMCPKit

@Suite("MCPDispatchLogic.negotiate — согласование ревизии протокола")
struct MCPProtocolVersionTests {
    @Test("Известная ревизия возвращается без изменений", arguments: [
        "2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"
    ])
    func knownRevisionEchoedBack(revision: String) {
        #expect(MCPDispatchLogic.negotiate(requested: revision) == revision)
    }

    @Test("Ревизия следующего поколения деградирует к заявляемой нами")
    func nextGenerationRevisionFallsBack() {
        #expect(MCPDispatchLogic.negotiate(requested: "2026-07-28") == "2025-06-18")
    }

    @Test("Пустая строка и мусор ведут себя так же, как незнакомая ревизия")
    func garbageFallsBackToo() {
        #expect(MCPDispatchLogic.negotiate(requested: "") == "2025-06-18")
        #expect(MCPDispatchLogic.negotiate(requested: "not-a-date") == "2025-06-18")
    }
}
