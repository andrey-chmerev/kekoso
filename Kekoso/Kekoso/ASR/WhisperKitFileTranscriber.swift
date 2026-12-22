//
//  WhisperKitFileTranscriber.swift
//  Kekoso
//

import Foundation
import WhisperKit

/// Файловое распознавание на Whisper — реализация `FileTranscribing` для моделей семейства
/// `.whisper` из каталога.
///
/// Появилась вместе с правилом «какая модель выбрана активной, та и распознаёт»: до 2026-08-29
/// очередь файлов, ссылок и записей созвонов работала на Parakeet v3 независимо от выбора
/// человека в библиотеке моделей, потому что другой реализации `FileTranscribing` просто не
/// существовало.
///
/// **Свой `WhisperKit`, а не общий с `WhisperKitASREngine`** — по той же причине, по какой
/// `FluidAudioFileTranscriber` держит свой `AsrManager`: диктовка и очередь работают
/// одновременно и независимо, а один экземпляр движка на двоих означал бы, что живая диктовка
/// ждёт, пока очередь дочитает часовую запись. Цена — модель в памяти дважды, и её платит только
/// тот, кто действительно распознаёт файлы.
///
/// **Времена слов запрашиваются явно** (`wordTimestamps: true`). Контракт `FileTranscribing`
/// требует сегменты с таймкодами: на них стоят субтитры, словарные замены и лента реплик
/// созвона. Без них лента созвона свелась бы к двум сплошным простыням текста, а отсев эха
/// перестал бы работать вовсе — ему нужно знать, что с чем совпало по времени.
actor WhisperKitFileTranscriber: FileTranscribing {
    private let model: ModelDescriptor
    private let installer: WhisperKitInstaller
    private let modelFolder: String
    private let tokenizerFolder: URL

    private var whisperKit: WhisperKit?

    /// - Parameters:
    ///   - model: описание варианта Whisper из каталога (`ModelCatalogue`).
    ///   - modelsDirectory: общий каталог `ModelStorage`, куда установщик кладёт веса и
    ///     токенайзер, — та же точка правды, что у `WhisperKitASREngine`.
    init(
        model: ModelDescriptor,
        modelsDirectory: URL,
        fileManager: FileManager = .default
    ) {
        self.model = model
        self.installer = WhisperKitInstaller(
            storage: ModelStorage(baseDirectory: modelsDirectory, fileManager: fileManager),
            fileManager: fileManager
        )
        self.modelFolder = WhisperKitInstaller.weightsDirectory(for: model, in: modelsDirectory).path
        self.tokenizerFolder = modelsDirectory
    }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        let kit = try await preparedKit()
        let duration = AudioFileDecoder.duration(of: url) ?? 0

        do {
            let results = try await kit.transcribe(
                audioPath: url.path,
                decodeOptions: WhisperDecodingLogic.options(for: language, wordTimestamps: true),
                callback: Self.progressCallback(duration: duration, report: progress)
            )

            let segments = results.flatMap { Self.segments(from: $0) }
            return Transcript(text: results.map(\.text).joined(), segments: segments)
        } catch let cancellation as CancellationError {
            // Не заворачивается в `FileTranscribingError` — по тому же правилу, что и у
            // `FluidAudioFileTranscriber`: очередь обязана отличать отменённую задачу от упавшей.
            throw cancellation
        } catch {
            throw FileTranscribingError.transcriptionFailed(String(describing: error))
        }
    }

    /// Прогресс по номеру окна: WhisperKit режет запись на отрезки по 30 секунд и сообщает,
    /// какой из них сейчас декодирует. Точной доли выполнения он не отдаёт, а эта оценка
    /// честная — она никогда не обгоняет работу и не откатывается назад.
    private nonisolated static func progressCallback(
        duration: TimeInterval,
        report: @escaping (Double) -> Void
    ) -> TranscriptionCallback? {
        guard duration > 0 else { return nil }

        return { update in
            let done = Double(update.windowId + 1) * windowLength
            report(min(1, done / duration))
            // `true` — продолжать: отмену обеспечивает отмена объемлющего `Task`, а не этот
            // возврат (см. контракт `FileTranscribing`).
            return true
        }
    }

    /// Длина окна, которым WhisperKit нарезает запись, — константа архитектуры Whisper.
    ///
    /// `nonisolated`: читается из колбэка прогресса, который WhisperKit вызывает со своей
    /// стороны (`@Sendable`), а без пометки свойство актора наследует изоляцию главным актором
    /// (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`) и оттуда недоступно.
    private nonisolated static let windowLength: TimeInterval = 30

    /// Конверсия результата WhisperKit в наши сегменты — единственное место, где типы WhisperKit
    /// (`TranscriptionResult`, `WordTiming`) стоят рядом с нашими.
    ///
    /// Предпочитаются времена **слов**; когда модель их не вернула (короткий отрезок, отказ
    /// выравнивания), берутся времена фразы целиком. Второе грубее, но лучше, чем сегменты без
    /// времени: следующие слои умеют работать с крупными кусками, а с нулевыми таймкодами — нет.
    private nonisolated static func segments(from result: TranscriptionResult) -> [Segment] {
        result.segments.flatMap { segment -> [Segment] in
            guard let words = segment.words, !words.isEmpty else {
                return [Segment(
                    text: segment.text,
                    startTime: TimeInterval(segment.start),
                    endTime: TimeInterval(segment.end)
                )]
            }

            return words.map { word in
                Segment(
                    text: word.word,
                    startTime: TimeInterval(word.start),
                    endTime: TimeInterval(word.end)
                )
            }
        }
    }

    private func preparedKit() async throws -> WhisperKit {
        if let whisperKit {
            return whisperKit
        }

        do {
            // R13: единственная защита офлайна на этом пути — не дать WhisperKit подняться без
            // локального токенайзера, иначе он молча уйдёт за ним на HuggingFace (тот же довод,
            // что в `WhisperKitASREngine.prepare`).
            try installer.verify(model)

            let config = WhisperKitConfig(modelFolder: modelFolder, tokenizerFolder: tokenizerFolder, download: false)
            let kit = try await WhisperKit(config)
            whisperKit = kit
            return kit
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            throw FileTranscribingError.prepareFailed(String(describing: error))
        }
    }
}
