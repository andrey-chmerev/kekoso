import Foundation

/// Для истории достаточно метаданных выбранного профиля. Промпт и ключи в запись не попадают.
nonisolated struct RewriteTrace: Codable, Equatable, Sendable {
    let profile: String
    let provider: String
    let model: String
    let effort: String?
    let seconds: TimeInterval
    let succeeded: Bool

    init(mode: DictationMode, seconds: TimeInterval, succeeded: Bool) {
        profile = mode.name
        provider = mode.provider.rawValue
        model = mode.modelID
        effort = mode.effort
        self.seconds = seconds
        self.succeeded = succeeded
    }
}

/// Отдельно от фазы микрофона: состояние обработки не должно менять поведение хоткея.
nonisolated enum DictationFeedback: Equatable {
    case listening
    case transcribing
    case editing
    case pasting
    case finished(pasted: Bool, rewrite: RewriteTrace?)
}

nonisolated struct DictationProfileLabel: Equatable {
    let name: String
    let provider: String?

    init(mode: DictationMode?) {
        name = mode?.name ?? Localized.text("Original · AI off")
        provider = mode?.provider.rawValue
    }
}

extension Notification.Name {
    static let dictationHistoryChanged = Notification.Name("Kekoso.dictationHistoryChanged")
}
