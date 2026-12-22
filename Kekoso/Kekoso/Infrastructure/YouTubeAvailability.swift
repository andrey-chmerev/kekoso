//
//  YouTubeAvailability.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Единственный шов, которым вся YouTube-ветка гасится для сборки Setapp (R21).
///
/// Условие сборки живёт
/// в `MCPYouTubeAvailability` (`KekosoMCPKit/MCPYouTubeAvailability.swift`), который линкуют
/// и это приложение, и хелпер `kekoso-mcp` — так признак читается из одного места обоими, а не
/// вычисляется независимо в каждом (см. doc-комментарий `MCPYouTubeAvailability`).
nonisolated enum YouTubeAvailability {
    static let isEnabled: Bool = MCPYouTubeAvailability.isEnabled
}
