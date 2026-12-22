import Foundation

/// Номер действует в пределах одной дорожки. Биометрические данные не сохраняем.
nonisolated struct VoiceInterval: Sendable {
    let voice: String
    let start: TimeInterval
    let end: TimeInterval
    var embedding: [Float] = []
}

nonisolated enum SpeakerLogic {
    static func label(_ number: Int) -> String {
        Localized.text("Speaker \(number)")
    }

    /// Размечаем целое слово, даже если на границе смены голоса оказались его подслоги.
    /// При равном пересечении предпочтение у более раннего интервала. Разрешаем
    /// небольшое расхождение границ ASR и детектора, но не переносим голос через тишину.
    static func attributed(_ transcript: Transcript, intervals: [VoiceInterval]) -> Transcript {
        let turns = intervals.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && $0.end > 0 && !$0.voice.isEmpty
        }.sorted { $0.start < $1.start }
        guard !turns.isEmpty else { return transcript }
        var segments = transcript.segments
        var ids: [String: Int] = [:]
        var cursor = 0
        var lastStart = -Double.infinity
        for word in WordTimingLogic.wordSpans(in: segments) {
            guard word.startTime.isFinite, word.endTime.isFinite, word.endTime >= word.startTime else { continue }
            if word.startTime < lastStart { cursor = 0 }
            lastStart = word.startTime
            while cursor < turns.count && turns[cursor].end < word.startTime - 0.45 { cursor += 1 }
            guard let voice = bestVoice(word, in: turns[cursor...]) else { continue }
            let number = ids[voice] ?? (ids.count + 1)
            ids[voice] = number
            for index in word.tokenRange { segments[index].speaker = number }
        }
        return Transcript(text: transcript.text, segments: segments)
    }

    private static func bestVoice(_ word: WordTimingLogic.WordSpan, in turns: ArraySlice<VoiceInterval>) -> String? {
        var winner: String?
        var best = -Double.infinity
        for turn in turns {
            if turn.start > word.endTime + 0.45 { break }
            let overlap = min(word.endTime, turn.end) - max(word.startTime, turn.start)
            if overlap >= -0.45 && overlap > best {
                winner = turn.voice
                best = overlap
            }
        }
        return winner
    }

    /// Одна граница для ленты разговора, текста и субтитров. Для старых записей
    /// без меток возвращается единый блок, как до включения разделения.
    static func runs(_ segments: [FileTranscriptSegment]) -> [ArraySlice<FileTranscriptSegment>] {
        guard !segments.isEmpty else { return [] }
        var groups: [ArraySlice<FileTranscriptSegment>] = []
        var start = 0
        for index in segments.indices.dropFirst() where segments[index].speaker != segments[start].speaker {
            groups.append(segments[start..<index])
            start = index
        }
        groups.append(segments[start...])
        return groups
    }

    static func dialogue(_ segments: [FileTranscriptSegment], original: String) -> String {
        guard segments.contains(where: { $0.speaker != nil }) else { return original }
        // Словарь может заменить фразу целиком, а движок — вернуть неполные таймкоды.
        // В обоих случаях полная расшифровка важнее подписей у обрывков текста.
        guard segments.map(\.text).joined().filter({ !$0.isWhitespace }) ==
                original.filter({ !$0.isWhitespace }) else { return original }
        return runs(segments).compactMap { group -> String? in
            let words = group.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return nil }
            guard let number = group.first?.speaker else { return words }
            return "\(group.first?.speakerName ?? label(number)): \(words)"
        }.joined(separator: "\n")
    }
}

nonisolated extension Segment {
    var stored: FileTranscriptSegment {
        FileTranscriptSegment(text: text, startTime: startTime, endTime: endTime, speaker: speaker)
    }
}

nonisolated extension FileTranscriptRecord {
    var dialogue: String { SpeakerLogic.dialogue(segments, original: text) }
}
