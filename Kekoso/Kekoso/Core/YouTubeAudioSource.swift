//
//  YouTubeAudioSource.swift
//  Kekoso
//

import Foundation

/// Загрузчик аудиодорожки YouTube-видео — за протоколом с первого дня (R19): у единственной
/// сегодняшней реализации, YouTubeKit, bus factor 1 (research.md ## Dependency Passport), а
/// смена библиотеки не должна требовать переписывать очередь и `AppEnvironment`, которые знают
/// о загрузчике только через эту узкую поверхность. Конкретный тип живёт в
/// `YouTubeKitAudioSource.swift` и встречается только в `AppEnvironment` (R19, собирает Task 28)
/// — здесь про него намеренно ничего не сказано.
protocol YouTubeAudioSource: Sendable {
    /// Скачивает только аудиодорожку видео по ссылке `url` и кладёт её во временный каталог
    /// задачи `jobID` (`TemporaryMediaStoring.directory(for:)`) — тот же каталог, куда пишет
    /// disk-backed путь FluidAudio, чтобы уборка (R31) не знала, кто именно оставил файл, см.
    /// doc-комментарий `TemporaryMediaStorage`.
    ///
    /// - Returns: путь к скачанному файлу и его длительность, посчитанная по PCM
    ///   (`AVAudioFile`), а не по `AVURLAsset.duration` — тот врёт ровно вдвое на DASH-m4a от
    ///   YouTube (research.md, Pitfall 1).
    /// - Parameter progress: доля скачанного, `0...1`. Зовётся по мере получения кусков; пока
    ///   полный размер файла неизвестен, не зовётся вовсе — полоса, ползущая по выдуманному
    ///   знаменателю, врёт заметнее, чем полоса, стоящая на месте.
    /// - Throws: `YouTubeAudioSourceError` — разные исходы для разных отказов (возрастное
    ///   ограничение, приватное видео, отсутствие сети и т.д.), не один общий провал на все
    ///   причины сразу.
    func downloadAudio(
        from url: URL,
        jobID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> YouTubeAudioDownload

    /// Название видео по ссылке, без скачивания дорожки. `nil` — YouTube его не отдал
    /// (видео недоступно, нет сети, ответ без `videoDetails`): подписью строки тогда остаётся
    /// сама ссылка, и это не отказ, а нормальный исход.
    ///
    /// Нужен для задач, у которых названия нет и взять его больше неоткуда: завершённая
    /// задача второй раз через скачивание не проходит, а именно там название и появляется
    /// (см. `TranscriptionQueue.backfillMissingTitles`). Отдельный метод, а не «скачай и
    /// возьми название», по очевидной причине: ради подписи строки тянуть мегабайты аудио
    /// нельзя.
    func title(for url: URL) async -> String?
}

/// Результат успешной загрузки — путь во временном хранилище и длительность.
nonisolated struct YouTubeAudioDownload: Sendable, Equatable {
    let fileURL: URL
    let duration: TimeInterval
    /// Название видео, если YouTube его отдал, — им подписывается строка очереди вместо
    /// длинной ссылки. `nil` не отказ: строка тогда остаётся подписана ссылкой.
    var title: String?
}

/// Отдельные случаи вместо одного общего провала: сеть, недоступность видео и повреждённая
/// загрузка — разные ситуации, которым позже понадобятся разные сообщения пользователю (AC20,
/// AC21 — вне этой задачи, но типизированный отказ уже здесь, чтобы не переделывать сигнатуру).
nonisolated enum YouTubeAudioSourceError: Error, Equatable {
    /// Ссылка не похожа на YouTube-видео — не тот хост или не нашёлся 11-символьный videoID.
    case invalidLink
    case videoUnavailable
    case videoPrivate
    case ageRestricted
    case liveStream
    case membersOnly
    case regionBlocked
    /// Среди потоков видео не нашлось аудиодорожки itag 140 (m4a AAC) — соседний с
    /// `.damagedDownload` исход, но до скачивания, а не после.
    case noAudioStream
    /// Скачанный файл не открылся как аудио (`MediaProbe` не вернул `.supported`).
    case damagedDownload
    /// Сеть недоступна, оборвалась или сервер ответил ошибкой — `reason` для логов, не для
    /// показа пользователю напрямую.
    case network(reason: String)
    /// Отказ извлечения потоков, не сведённый ни к одному из типизированных случаев выше —
    /// `reason` для логов.
    case extraction(reason: String)
}

extension YouTubeAudioSourceError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidLink:
            return Localized.text("This doesn't look like a YouTube link")
        case .videoUnavailable:
            return Localized.text("Video unavailable")
        case .videoPrivate:
            return Localized.text("Video is private")
        case .ageRestricted:
            return Localized.text("Video is age restricted")
        case .liveStream:
            return Localized.text("Can't download a live stream")
        case .membersOnly:
            return Localized.text("Video is members only")
        case .regionBlocked:
            return Localized.text("Video is not available in your region")
        case .noAudioStream:
            return Localized.text("No downloadable audio track found for this video")
        case .damagedDownload:
            return Localized.text("Downloaded audio file is damaged")
        case .network(let reason):
            return Localized.text("Network error: \(reason)")
        case .extraction(let reason):
            return Localized.text("Couldn't read video info: \(reason)")
        }
    }
}
