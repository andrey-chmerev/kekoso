//
//  AudioFileDecoder.swift
//  Kekoso
//

import AVFoundation
import Foundation

/// Декодирование аудиофайла в моно 16 кГц — формат, в котором работают все движки
/// распознавания и эхоподавитель.
///
/// Отдельным типом, потому что путь этот нужен трём независимым местам: эхоподавителю
/// (`EchoCanceller`), файловому распознаванию на движках без собственной работы с файлами
/// (`SenseVoiceFileTranscriber`) и всему, что появится после. Три копии одного цикла
/// `AVAudioConverter` разошлись бы в мелочах — а мелочи здесь означают тишину вместо звука.
nonisolated enum AudioFileDecoder {
    /// Частота, в которой работает распознавание.
    static let sampleRate: Double = 16000

    /// Сколько кадров исходного файла читается за раз.
    private static let readCapacity: AVAudioFrameCount = 16384

    /// Декодирует файл в моно 16 кГц.
    ///
    /// - Returns: сэмплы или `nil`, если файл не открылся, пуст или длиннее `maximumDuration`.
    ///   Ограничение по длительности — забота вызывающего: он один знает, сколько может
    ///   позволить себе держать в памяти.
    static func decode(_ url: URL, maximumDuration: TimeInterval = .infinity) -> [Float]? {
        var samples: [Float] = []
        let decoded = stream(url, maximumDuration: maximumDuration) { duration in
            samples.reserveCapacity(Int(duration * sampleRate) + Int(sampleRate))
        } onSamples: { chunk, count in
            samples.append(contentsOf: UnsafeBufferPointer(start: chunk, count: count))
        }
        return decoded ? samples : nil
    }

    /// Строит карту громкости файла, не поднимая его в память целиком.
    ///
    /// Отдельно от `decode` именно ради этого: карта часового разговора весит семьдесят тысяч
    /// чисел, а его сэмплы — 230 МБ, и держать их ради одного вопроса «где здесь тишина» незачем.
    ///
    /// - Returns: карта или `nil`, если файл не открылся.
    static func loudnessMap(
        of url: URL,
        windowLength: TimeInterval = AudioLoudnessMap.defaultWindowLength
    ) -> AudioLoudnessMap? {
        let windowSize = max(1, Int(sampleRate * windowLength))
        var peaks: [Float] = []
        // Пик окна, начатого в прошлом буфере: границы буферов не совпадают с границами окон,
        // и без переноса каждый стык давал бы лишнее короткое окно со своим пиком.
        var carryPeak: Float = 0
        var carryCount = 0

        let decoded = stream(url) { duration in
            peaks.reserveCapacity(Int(duration / windowLength) + 1)
        } onSamples: { chunk, count in
            var index = 0
            while index < count {
                let take = min(windowSize - carryCount, count - index)
                for position in index..<(index + take) {
                    carryPeak = max(carryPeak, abs(chunk[position]))
                }
                carryCount += take
                index += take

                if carryCount == windowSize {
                    peaks.append(carryPeak)
                    carryPeak = 0
                    carryCount = 0
                }
            }
        }
        guard decoded else { return nil }

        // Последнее окно неполное — оно всё равно часть записи, и звук в нём считается.
        if carryCount > 0 { peaks.append(carryPeak) }
        return AudioLoudnessMap(peaks: peaks, windowLength: windowLength)
    }

    /// Общий проход по файлу: декодирует его в моно 16 кГц и отдаёт порции сэмплов вызывающему.
    ///
    /// Сердце обоих публичных методов. Держать здесь одну копию цикла `AVAudioConverter`
    /// обязательно: две разошлись бы в мелочах, а мелочи на этом пути означают тишину вместо
    /// звука.
    ///
    /// - Returns: удалось ли прочитать файл целиком.
    private static func stream(
        _ url: URL,
        maximumDuration: TimeInterval = .infinity,
        onStart: (TimeInterval) -> Void,
        onSamples: (UnsafePointer<Float>, Int) -> Void
    ) -> Bool {
        guard let file = try? AVAudioFile(forReading: url) else { return false }

        let sourceFormat = file.processingFormat
        let duration = Double(file.length) / sourceFormat.sampleRate
        guard duration > 0, duration <= maximumDuration else { return false }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else { return false }

        let ratio = sampleRate / sourceFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(readCapacity) * ratio) + 1024
        onStart(duration)

        while true {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
                return false
            }

            let status = converter.convert(
                to: buffer,
                error: nil,
                withInputFrom: input(from: file, format: sourceFormat)
            )
            if let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                onSamples(channel, Int(buffer.frameLength))
            }

            switch status {
            case .haveData:
                continue
            case .error:
                return false
            case .endOfStream, .inputRanDry:
                return true
            @unknown default:
                return true
            }
        }
    }

    /// Поставщик исходных кадров для конвертера: читает файл порциями и сообщает о его конце.
    private static func input(from file: AVAudioFile, format: AVAudioFormat) -> AVAudioConverterInputBlock {
        { _, outStatus in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: readCapacity),
                  (try? file.read(into: buffer)) != nil,
                  buffer.frameLength > 0 else {
                outStatus.pointee = .endOfStream
                return nil
            }
            outStatus.pointee = .haveData
            return buffer
        }
    }

    /// Длительность файла в секундах. `nil` — файл не открылся.
    static func duration(of url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        guard format.sampleRate > 0 else { return nil }
        return Double(file.length) / format.sampleRate
    }
}
