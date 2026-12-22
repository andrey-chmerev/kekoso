//
//  MediaProbe.swift
//  Kekoso
//

import AVFoundation
import Foundation

/// Что вообще можно сделать с этим файлом — решается попыткой открытия, а не расширением
/// и не `UTType`. Оба лгут (Pitfall 3 из research.md): `.wma`/`.webm` проходят проверку типа,
/// но не декодируются, а `.mkv` вообще не имеет зарегистрированного UTI.
///
/// `channelCount` заполняется всегда вместе с `.supported` — это часть проверки R30: сама
/// проверка «не потерялся ли канал при сведении в моно» делается позже, отдельной задачей,
/// но число каналов исходного файла обязано быть видно уже на этом шаге, а не потеряно.
nonisolated enum MediaProbeResult: Sendable, Equatable {
    case supported(duration: TimeInterval, channelCount: Int)
    case noAudioTrack
    case protectedContent
    case unsupportedFormat
    case damaged
}

/// Проверка медиафайла до постановки в очередь (R5, R6).
///
/// Три независимых источника лжи, из-за которых расширение/UTType не годятся для решения
/// «поддерживается ли файл»: `.wma`/`.webm` заявляют себя как аудио/видео, но не декодируются;
/// `.mkv` не имеет UTI вовсе; `.opus`/`.oga` открываются только с macOS 15.4, а deployment
/// target проекта — 14.0 (Pitfall 5), то есть ответ зависит от версии ОС в рантайме. Поэтому
/// единственный источник истины — реальная попытка открыть файл через `AVFoundation`.
nonisolated enum MediaProbe {
    /// Открывает файл и решает его судьбу.
    ///
    /// Порядок проверок важен:
    /// 1. `hasProtectedContent` — **до** любого чтения дорожек, иначе защищённый файл
    ///    прочитался бы как обычный неподдерживаемый (см. Action задачи).
    /// 2. Наличие аудиодорожки — через `try await loadTracks(withMediaType:)`, синхронное
    ///    `asset.tracks` не используется нигде (deprecated с macOS 13, Pitfall 6).
    /// 3. Длительность и число каналов — через `AVAudioFile`, а не `asset.duration`:
    ///    на DASH-m4a от YouTube `asset.duration` врёт ровно вдвое (Pitfall 1).
    ///
    /// Ошибки на шагах 1–2 разводятся по коду `AVError`, а не схлопываются в один исход
    /// (Pitfall 4): `.fileFormatNotRecognized` (`-11828`) — контейнер в принципе не опознан
    /// (например, `.mkv`, у которого демуксера нет вовсе), это `.unsupportedFormat`; любой
    /// другой код на этом шаге — включая `.fileFailedToParse` (`-11829`), эмпирически
    /// подтверждённый на файле с испорченным заголовком, но опознанным по расширению
    /// расширением/типом контейнером — означает «контейнер опознан, но не разобрался»,
    /// то есть `.damaged`. На шаге 3 `AVAudioFile` вызывается только для файла, чей контейнер
    /// уже успешно опознан и дорожка уже найдена — поэтому любая ошибка здесь (в частности,
    /// `1954115647`, `'typ?'`) однозначно означает повреждённость, а не неподдерживаемый формат.
    static func probe(url: URL) async -> MediaProbeResult {
        let asset = AVURLAsset(url: url)

        let isProtected: Bool
        do {
            isProtected = try await asset.load(.hasProtectedContent)
        } catch {
            return classifyAssetError(error)
        }
        if isProtected {
            return .protectedContent
        }

        let audioTracks: [AVAssetTrack]
        do {
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            return classifyAssetError(error)
        }

        guard !audioTracks.isEmpty else {
            return .noAudioTrack
        }

        do {
            let audioFile = try AVAudioFile(forReading: url)
            let duration = Double(audioFile.length) / audioFile.fileFormat.sampleRate
            let channelCount = Int(audioFile.fileFormat.channelCount)
            return .supported(duration: duration, channelCount: channelCount)
        } catch {
            return .damaged
        }
    }

    /// Различает «контейнер не опознан вовсе» и «контейнер опознан, но испорчен» по коду
    /// ошибки `AVFoundationErrorDomain`. Только `.fileFormatNotRecognized` — неподдерживаемый
    /// формат; всё остальное на этом шаге (включая `.fileFailedToParse`) — повреждённый файл.
    private static func classifyAssetError(_ error: Error) -> MediaProbeResult {
        let nsError = error as NSError
        guard nsError.domain == AVFoundationErrorDomain,
              nsError.code == AVError.fileFormatNotRecognized.rawValue else {
            return .damaged
        }
        return .unsupportedFormat
    }

    /// Энергия (RMS) по каждому каналу исходного файла — проверка предпосылки для R30/OQ1:
    /// канал с сигналом не должен быть неотличим от тишины ещё до всякого сведения в моно.
    /// Само сведение и его корректность проверяются не здесь, а живым движком распознавания —
    /// `KekosoTests` его не линкует, поэтому это лишь измерение «на входе», а не полная
    /// гарантия R30 (см. `docs/specs/files-and-links/integrity-check.md`).
    ///
    /// Как и `probe(url:)`, читает файл через `AVAudioFile`, а не `AVAssetReader` — тот же
    /// повод: для целей измерения энергии подходит уже используемый в проекте путь, а вопрос
    /// «нужен ли свой препроцессинг через `AVAssetReader`» решается по итогам ручной проверки
    /// на живом движке (OQ1), а не здесь.
    static func channelEnergies(url: URL) throws -> [Double] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard channelCount > 0, file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
        else {
            return Array(repeating: 0, count: channelCount)
        }
        try file.read(into: buffer)
        guard let channelData = buffer.floatChannelData else {
            return Array(repeating: 0, count: channelCount)
        }

        let frameLength = Int(buffer.frameLength)
        return (0..<channelCount).map { channel in
            let samples = channelData[channel]
            var sumOfSquares: Double = 0
            for frame in 0..<frameLength {
                let sample = Double(samples[frame])
                sumOfSquares += sample * sample
            }
            return frameLength > 0 ? (sumOfSquares / Double(frameLength)).squareRoot() : 0
        }
    }
}
