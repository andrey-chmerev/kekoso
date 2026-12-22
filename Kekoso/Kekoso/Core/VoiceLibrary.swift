import Combine
import Foundation

/// За пределы приложения передаются только имя и идентификатор. Вектор остаётся на Mac.
nonisolated struct RememberedVoice: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let vector: [Float]
    let recordingID: UUID
    let speaker: Int
}

nonisolated enum VoiceMatching {
    /// Привязываем голос по времени, поскольку номера кластеров при повторном
    /// анализе могут поменяться. Секунды сомнительного пересечения не учитываем.
    static func samples(lines: [CallTranscriptLine], intervals: [VoiceInterval]) -> [Int: [Float]] {
        var durations: [Int: [String: Double]] = [:]
        var vectors: [String: [Float]] = [:]
        let turns = intervals.sorted { $0.start < $1.start }
        var cursor = 0
        for line in lines.sorted(by: { $0.startTime < $1.startTime }) where line.track == .system {
            guard let number = line.speaker else { continue }
            while cursor < turns.count && turns[cursor].end <= line.startTime { cursor += 1 }
            for turn in turns[cursor...] {
                guard turn.start < line.endTime else { break }
                let overlap = min(turn.end, line.endTime) - max(turn.start, line.startTime)
                guard overlap > 0, !turn.embedding.isEmpty else { continue }
                durations[number, default: [:]][turn.voice, default: 0] += overlap
                vectors[turn.voice] = turn.embedding
            }
        }
        return durations.compactMapValues { times in
            guard let best = times.max(by: { $0.value < $1.value }),
                  best.value >= 6, best.value >= times.values.reduce(0, +) * 0.85,
                  let vector = vectors[best.key] else { return nil }
            let length = sqrt(vector.reduce(Float.zero) { $0 + $1 * $1 })
            guard length.isFinite, length > 0 else { return nil }
            return vector.map { $0 / length }
        }
    }

    /// Проверяем отрыв и от другого профиля, и от другого участника той же встречи.
    /// Автоматические догадки никогда не пополняют библиотеку.
    static func matches(_ samples: [Int: [Float]], profiles: [RememberedVoice]) -> [Int: RememberedVoice] {
        var candidates: [Int: RememberedVoice] = [:]
        var scores: [Int: Float] = [:]
        for (number, sample) in samples {
            let ranked = profiles.compactMap { profile -> (RememberedVoice, Float)? in
                guard profile.vector.count == sample.count, !sample.isEmpty else { return nil }
                let score = zip(profile.vector, sample).reduce(Float.zero) { $0 + $1.0 * $1.1 }
                return score.isFinite ? (profile, score) : nil
            }.sorted { $0.1 > $1.1 }
            guard let best = ranked.first, best.1 >= 0.72,
                  best.1 - (ranked.dropFirst().first?.1 ?? 0) >= 0.10 else { continue }
            candidates[number] = best.0
            scores[number] = best.1
        }
        return candidates.filter { number, voice in
            !candidates.contains { other, candidate in
                other != number && candidate.id == voice.id && scores[other, default: 0] + 0.10 > scores[number, default: 0]
            }
        }
    }
}

@MainActor
final class VoiceLibrary: ObservableObject {
    @Published private(set) var profiles: [RememberedVoice] = []
    private let file: URL
    private var unreadable = false

    init(file: URL) {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            profiles = try JSONDecoder().decode([RememberedVoice].self, from: Data(contentsOf: file))
        } catch { unreadable = true }
    }

    func forget(_ id: UUID) throws {
        guard profiles.contains(where: { $0.id == id }) else { throw VoiceError.unavailable }
        try persist(profiles.filter { $0.id != id })
    }

    func remember(_ voice: RememberedVoice) throws {
        var updated = profiles.filter { $0.recordingID != voice.recordingID || $0.speaker != voice.speaker }
        guard !updated.contains(where: { $0.name.localizedCaseInsensitiveCompare(voice.name) == .orderedSame })
        else { throw VoiceError.duplicate }
        updated.append(voice)
        try persist(updated)
    }

    func persist(_ updated: [RememberedVoice]) throws {
        guard !unreadable else { throw VoiceError.unavailable }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(updated)
        try data.write(to: file, options: .atomic)
        profiles = updated
    }
}

nonisolated enum VoiceError: LocalizedError {
    case unavailable, duplicate, busy, insufficient, noTiming, invalidName

    var errorDescription: String? {
        switch self {
        case .unavailable: Localized.text("Speaker unavailable. Reopen the recording and try again.")
        case .duplicate: Localized.text("This name is already saved. Use a distinct name or forget the old voice.")
        case .busy: Localized.text("Wait for the current recording or transcription to finish.")
        case .insufficient: Localized.text("Not enough clear speech. Save the name for this call only.")
        case .noTiming: Localized.text("Couldn’t match the saved text to the audio. Try Transcribe Again.")
        case .invalidName: Localized.text("Use a name of up to 80 characters on one line.")
        }
    }
}
