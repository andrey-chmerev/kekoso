//
//  YouTubeFailureText.swift
//  Kekoso
//

import Foundation

/// Переводит `YouTubeAudioSourceError` в текст, который увидит человек — отдельная чистая
/// функция вместо прямого использования `errorDescription`: у большинства случаев он уже
/// пользовательский (`.ageRestricted` → «Video is age restricted» и т.п.), но `.network` и
/// `.extraction` несут `reason` для логов, не для показа напрямую (см. doc-комментарий
/// `YouTubeAudioSourceError`) — здесь для этих двух заведены отдельные понятные тексты,
/// различимые между собой и с остальными отказами (анти-паттерн проекта — не схлопывать
/// разные отказы в одно общее «не удалось скачать»). `.network` прямо называет сеть и
/// предлагает повтор (AC21).
nonisolated enum YouTubeFailureText {
    static func message(for error: YouTubeAudioSourceError) -> String {
        switch error {
        case .network:
            return Localized.text("No internet connection. Check your connection and try again.")
        case .extraction:
            return Localized.text("Couldn't read this video right now. Try again in a moment.")
        default:
            return error.errorDescription ?? Localized.text("Couldn't download this video.")
        }
    }
}
