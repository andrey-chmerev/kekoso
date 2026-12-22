import Foundation

/// При обрыве питания последний пакет ADTS может оказаться записан лишь частично.
/// Считываем заголовки подряд без декодирования PCM и без поиска ложных границ внутри звука.
nonisolated struct InterruptedCallAudio: Sendable {
    let tracks: [RecordingTrack: URL]
    let duration: TimeInterval

    static func recover(_ urls: [RecordingTrack: URL]) async -> Self {
        var tracks: [RecordingTrack: URL] = [:]
        var duration: TimeInterval = 0
        for (track, url) in urls {
            guard let playable = try? completePackets(in: url),
                  case .supported(let seconds, _) = await MediaProbe.probe(url: playable),
                  seconds.isFinite, seconds > 0 else { continue }
            tracks[track] = playable
            duration = max(duration, seconds)
        }
        return Self(tracks: tracks, duration: duration)
    }

    /// Повреждённую дорожку оставляем нетронутой. Копия появляется только при обрыве
    /// внутри пакета, атомарно, поэтому второй сбой во время восстановления безопасен.
    static func completePackets(in url: URL) throws -> URL? {
        guard url.pathExtension == "aac" else { return url }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let end = data.withUnsafeBytes { bytes in
            var offset = 0
            while bytes.count - offset >= 7 {
                guard bytes[offset] == 0xff, bytes[offset + 1] & 0xf6 == 0xf0 else { break }
                let length = Int(bytes[offset + 3] & 3) << 11
                    | Int(bytes[offset + 4]) << 3
                    | Int(bytes[offset + 5]) >> 5
                guard length > 7, length <= bytes.count - offset else { break }
                offset += length
            }
            return offset
        }
        guard end > 0 else { return nil }
        guard end < data.count else { return url }
        let copy = url.deletingPathExtension().appendingPathExtension("recovered.aac")
        try data.prefix(end).write(to: copy, options: .atomic)
        return copy
    }
}
