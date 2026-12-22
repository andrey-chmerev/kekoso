//
//  SenseVoiceFileTranscriber.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Файловое распознавание на SenseVoice — реализация `FileTranscribing` для модели семейства
/// `.senseVoice` из каталога.
///
/// Появилась вместе с правилом «какая модель выбрана активной, та и распознаёт» (2026-08-29).
///
/// **Работа с файлом здесь своя, а не библиотечная.** FluidAudio умеет читать файл сам, но
/// только для Parakeet; SenseVoice принимает лишь массив сэмплов и не длиннее тридцати секунд за
/// раз. Поэтому файл декодируется (`AudioFileDecoder`) и режется теми же правилами, что уже
/// работают на диктовке (`SenseVoiceChunkingLogic`), — второго набора правил нарезки в проекте
/// быть не должно.
///
/// **Таймкоды здесь оценочные** (`EstimatedTimingLogic`), потому что модель не отдаёт никаких.
/// Это ограничение самой SenseVoice, и оно видно человеку: субтитры и границы реплик созвона
/// получаются грубее, чем на Parakeet или Whisper.
actor SenseVoiceFileTranscriber: FileTranscribing {
    private let modelsDirectory: URL
    private let encoderPrecision: SenseVoiceEncoderPrecision
    private var manager: SenseVoiceManager?

    /// Предел длительности файла.
    ///
    /// Файл распаковывается в память целиком: два часа — это 128 МБ сэмплов, и это потолок,
    /// который приложение может себе позволить, не рискуя вытеснить саму модель. Parakeet и
    /// Whisper такого предела не имеют — они читают файл сами, порциями.
    nonisolated static let maximumDuration: TimeInterval = 2 * 3600

    init(modelsDirectory: URL, encoderPrecision: SenseVoiceEncoderPrecision = .int8) {
        self.modelsDirectory = modelsDirectory
        self.encoderPrecision = encoderPrecision
    }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        guard let samples = AudioFileDecoder.decode(url, maximumDuration: Self.maximumDuration) else {
            throw FileTranscribingError.transcriptionFailed(
                "could not read \(url.lastPathComponent) — the file is unreadable or longer than two hours"
            )
        }

        let manager = try await preparedManager()
        let windows = SenseVoiceChunkingLogic.windows(sampleCount: samples.count)
        guard !windows.isEmpty else { return Transcript(text: "") }

        var segments: [Segment] = []
        var texts: [String] = []

        for (index, window) in windows.enumerated() {
            // Отмена между окнами: часовая запись — это минуты работы, и человек, отменивший
            // задачу, не должен ждать её конца (то же правило, что на диктовке).
            try Task.checkCancellation()

            let chunk = SenseVoiceChunkingLogic.padded(Array(samples[window]))
            let text: String
            do {
                text = try await manager.transcribe(audio: chunk)
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch {
                throw FileTranscribingError.transcriptionFailed(String(describing: error))
            }

            texts.append(text)
            segments.append(contentsOf: EstimatedTimingLogic.segments(
                text: text,
                from: Double(window.lowerBound) / AudioFileDecoder.sampleRate,
                to: Double(window.upperBound) / AudioFileDecoder.sampleRate,
                skippingLeadingShare: index == 0 ? 0 : Self.overlapShare
            ))

            progress(Double(index + 1) / Double(windows.count))
        }

        // Текст целиком собирается штатной склейкой окон, а не из сегментов: она снимает дубли
        // на швах по совпадению слов и делает это точнее, чем отбрасывание по доле времени,
        // которым приходится обходиться сегментам.
        return Transcript(text: SenseVoiceChunkingLogic.merge(texts), segments: segments)
    }

    /// Какая доля слов окна приходится на перекрытие с предыдущим — два секунды из тридцати.
    private nonisolated static let overlapShare = Double(SenseVoiceChunkingLogic.overlapSamples)
        / Double(SenseVoiceChunkingLogic.maximumWindowSamples)

    private func preparedManager() async throws -> SenseVoiceManager {
        if let manager {
            return manager
        }

        do {
            let models = try SenseVoiceModels.load(from: modelsDirectory, precision: encoderPrecision)
            let newManager = SenseVoiceManager(models: models)
            manager = newManager
            return newManager
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            throw FileTranscribingError.prepareFailed(String(describing: error))
        }
    }
}
