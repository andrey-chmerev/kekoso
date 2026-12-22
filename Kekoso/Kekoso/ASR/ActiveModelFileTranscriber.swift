//
//  ActiveModelFileTranscriber.swift
//  Kekoso
//

import Foundation
import os

/// Файловое распознавание на **той модели, которую человек выбрал активной**.
///
/// До 2026-08-29 очередь файлов, ссылок и записей созвонов была намертво прибита к Parakeet v3:
/// `AppEnvironment` создавал `FluidAudioFileTranscriber()` без параметров, и выбор в библиотеке
/// моделей на неё не влиял вовсе. Человек, поставивший Whisper ради качества на смешанной речи,
/// получал его только в диктовке, а свои созвоны по-прежнему читал Parakeet — и никакой надписи
/// об этом на экране не было.
///
/// Модель разрешается **на каждую задачу**, а не один раз при сборке графа: между двумя файлами
/// в очереди человек может сменить модель в библиотеке, и следующая задача обязана считаться уже
/// новой. Прежний транскрайбер при этом отпускается, и его модель уходит из памяти.
///
/// `actor` — по той же причине, что и у самих транскрайберов: держит между вызовами загруженную
/// модель (не перезагружать её на каждый файл очереди), а мутируемое состояние обязано быть
/// изолировано.
actor ActiveModelFileTranscriber: FileTranscribing {
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "file-transcription")

    private let storage: ModelStorage
    private let installedModels: @Sendable () -> [ModelDescriptor]
    private let activeModelIdentifier: @Sendable () -> String?
    private let makeTranscriber: @Sendable (ModelDescriptor, ModelStorage) -> FileTranscribing
    private let modelLanguage: @Sendable (String) -> ASRLanguage?

    /// Транскрайбер, поднятый под текущую активную модель, и её идентификатор.
    private var current: (identifier: String, transcriber: FileTranscribing)?

    /// - Parameters:
    ///   - storage: хранилище моделей — путь, по которому фабрика найдёт бандлы.
    ///   - installedModels: что установлено на диске **сейчас**. Замыканием, а не ссылкой на
    ///     `ModelStore`: список меняется, пока приложение работает, и снимок, взятый при сборке
    ///     графа, устарел бы к первой же установке новой модели.
    ///   - activeModelIdentifier: что человек выбрал активным — тем же приёмом и по той же
    ///     причине.
    ///   - modelLanguage: язык, назначенный модели в Models library (`Auto` — `nil`), по её
    ///     идентификатору. Замыканием и по той же причине: настройка меняется, пока приложение
    ///     работает.
    ///   - makeTranscriber: как построить транскрайбер под модель. Шов для тестов: подставив
    ///     его, можно проверить смену модели без единого байта весов на диске.
    init(
        storage: ModelStorage,
        installedModels: @escaping @Sendable () -> [ModelDescriptor],
        activeModelIdentifier: @escaping @Sendable () -> String?,
        modelLanguage: @escaping @Sendable (String) -> ASRLanguage? = { _ in nil },
        makeTranscriber: @escaping @Sendable (ModelDescriptor, ModelStorage) -> FileTranscribing
            = FileTranscriberFactory.make
    ) {
        self.storage = storage
        self.installedModels = installedModels
        self.activeModelIdentifier = activeModelIdentifier
        self.modelLanguage = modelLanguage
        self.makeTranscriber = makeTranscriber
    }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        // Карта громкости — общая на все попытки: файл за это время не меняется, а читать его
        // заново на каждую значило бы платить лишним проходом по часовой записи.
        let loudness = AudioFileDecoder.loudnessMap(of: url)
        var transcript = Transcript(text: "")

        // Повтор — потому что модель срывается **недетерминированно**: тот же файл то
        // распознаётся, то отдаёт пустоту (`TranscriptRecoveryLogic`). Повторяется только
        // пустой ответ на записи, в которой звук есть.
        for attempt in 1...TranscriptRecoveryLogic.maximumAttempts {
            let active = try resolved()
            // Язык строки перебивает язык модели, а его отсутствие (`Auto` в строке) означает
            // «как настроена модель», а не «игнорируй настройку»: настройка модели — это и есть
            // умолчание для всего, что она распознаёт, включая папку-наблюдателя и Services,
            // у которых своего пикера нет вовсе.
            let hint = language ?? modelLanguage(active.identifier)
            transcript = try await active.transcriber.transcribe(fileAt: url, language: hint, progress: progress)
            guard TranscriptRecoveryLogic.shouldRetry(
                transcript: transcript,
                loudness: loudness,
                attempt: attempt
            ) else { break }
            logger.warning("Расшифровка пуста при живом звуке — попытка \(attempt + 1)")
        }

        // Обе чистки стоят здесь, а не в каждом транскрайбере: через этот тип проходит **всё**
        // файловое распознавание — файлы, ссылки и обе дорожки каждого созвона, — и любая
        // модель, которую человек выберет активной. Копия в трёх транскрайберах разошлась бы, а
        // четвёртый появился бы без неё вовсе.
        transcript = TranscriptRecoveryLogic.cleaned(transcript)
        guard let loudness else { return transcript }

        let cleaned = HallucinatedSegmentLogic.cleaned(transcript, loudness: loudness)
        let dropped = transcript.segments.count - cleaned.segments.count
        if dropped > 0 {
            logger.info("Отсеяно реплик без звука: \(dropped) из \(transcript.segments.count)")
        }
        return cleaned
    }

    /// Транскрайбер под активную модель, поднятый или взятый готовым, вместе с её
    /// идентификатором — по нему читается назначенный модели язык.
    private func resolved() throws -> (identifier: String, transcriber: FileTranscribing) {
        guard let model = ActiveModelLogic.resolve(
            stored: activeModelIdentifier(),
            installed: installedModels()
        ) else {
            // Тот же диагноз, что видит диктовка при пустой библиотеке, но здесь он обязан
            // дойти до человека ошибкой задачи: очередь молча не распознает файл, и без
            // объяснения это выглядит как поломка.
            throw FileTranscribingError.prepareFailed(
                Localized.text("no speech model is installed — install one in the Models library")
            )
        }

        if let current, current.identifier == model.identifier {
            return current
        }

        logger.info("file transcription switches to model \(model.identifier, privacy: .public)")
        let transcriber = makeTranscriber(model, storage)
        let resolved = (identifier: model.identifier, transcriber: transcriber)
        current = resolved
        return resolved
    }
}
