//
//  YouTubeKitAudioSource.swift
//  Kekoso
//

import Foundation
import os
import YouTubeKit

/// Реализация `YouTubeAudioSource` на YouTubeKit 0.4.9 — единственное место проекта, которое
/// импортирует этот пакет (R19): все его типы (`YouTube`, `Stream`, `YouTubeKitError`, …)
/// остаются деталью этого файла и не протекают за его пределы.
///
/// `methods: [.local]` — жёстко, без альтернативы и без чтения из настроек (R20). У библиотеки
/// есть второй режим извлечения потоков, который отправляет трафик через сторонний сервер на
/// Cloudflare Workers автора пакета (README пакета, раздел "Remote Fallback") — прямое
/// нарушение обещания локальности (research.md, Pitfall 20). `YouTubeRemoteModeGuardTests`
/// (в тестовой цели) проверяет по исходникам всего таргета `Kekoso`, что этот режим нигде не
/// появляется — не полагаясь на то, что код-ревью его не пропустит.
nonisolated struct YouTubeKitAudioSource: YouTubeAudioSource {
    private let temporaryStorage: TemporaryMediaStoring
    private let urlSession: URLSession
    /// `nonisolated(unsafe)` — по той же причине, что и у `ModelStorage.fileManager`:
    /// `FileManager` не `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    private nonisolated(unsafe) let fileManager: FileManager

    /// В продакшене — `URLSession.shared` и `FileManager.default`, в тестах —
    /// `URLSessionConfiguration` на `file://`-фикстурах для части, которая не ходит в сеть YouTube
    /// (см. `downloadAndProbe`).
    init(
        temporaryStorage: TemporaryMediaStoring,
        urlSession: URLSession = .shared,
        fileManager: FileManager = .default
    ) {
        self.temporaryStorage = temporaryStorage
        self.urlSession = urlSession
        self.fileManager = fileManager
    }

    /// Имя файла скачанной дорожки в каталоге задачи. Знание о нём живёт здесь, а не у
    /// вызывающей очереди: та не должна знать, как именно этот источник называет свои файлы.
    private static let audioFileName = "audio.m4a"

    func downloadAudio(
        from url: URL,
        jobID: UUID,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> YouTubeAudioDownload {
        // Дорожка могла остаться от прерванного прогона этой же задачи — например, от паузы
        // ради диктовки, которая temp-файлы больше не убирает (REV-2). Тогда качать заново
        // незачем. Годность решает проба, а не факт существования файла: прогон, прерванный
        // посреди загрузки, оставляет неполный файл, и он должен быть перекачан.
        if let reused = await existingDownload(jobID: jobID) {
            return reused
        }

        // Замер частей загрузки по отдельности (`TranscriptionTiming.swift`): извлечение потока
        // и скачивание дорожки тянут время совсем по-разному, а снаружи обе выглядят одной
        // фазой «Downloading».
        //
        // Каждая часть пишется сразу, как закончилась, а не одной строкой в конце: пока
        // загрузка идёт, диагностика нужнее всего — иначе в логе тишина ровно в тот момент,
        // когда человек смотрит, не завис ли раздел.
        let totalTimer = PhaseTimer()
        let videoID = try Self.videoID(from: url)

        let extractTimer = PhaseTimer()
        let resolved = try await resolveAudioStream(videoID: videoID)
        log(label: "youtube.extract", phase: "extract", elapsed: extractTimer.elapsed)

        let downloadTimer = PhaseTimer()
        var download = try await downloadAndProbe(
            streamURL: resolved.url,
            destinationFileName: Self.audioFileName,
            jobID: jobID,
            progress: progress
        )
        download.title = resolved.title
        let timing = TranscriptionTimingLogic.summary(
            label: "youtube.fetch",
            phases: [.init("fetch+probe", downloadTimer.elapsed)],
            total: totalTimer.elapsed,
            mediaDuration: download.duration,
            realtimePhase: "fetch+probe"
        )
        TranscriptionTimingLog.logger.info("\(timing, privacy: .public)")
        return download
    }

    /// Название видео без скачивания дорожки (`YouTubeAudioSource.title(for:)`).
    ///
    /// Запрос за потоками здесь всё же делается — `metadata` у YouTubeKit читает
    /// `videoDetails` из того же ответа, отдельной ручки «только название» у библиотеки нет.
    /// Но это один сетевой запрос вместо десятков мегабайт аудио, и он идёт только по явной
    /// нужде: у задачи-ссылки нет названия, а показать в списке нечего, кроме URL.
    func title(for url: URL) async -> String? {
        guard let videoID = try? Self.videoID(from: url) else { return nil }
        let video = YouTube(videoID: videoID, methods: [.local])
        // Отказ здесь ничего не ломает: строка останется подписана ссылкой, как и была.
        guard let title = try? await video.metadata?.title else { return nil }
        return title
    }

    /// Одна законченная часть загрузки в лог замеров. Отдельный метод — чтобы вызов на месте
    /// оставался одной строкой и не разрывал сам конвейер загрузки.
    private func log(label: String, phase: String, elapsed: Duration) {
        let timing = TranscriptionTimingLogic.summary(
            label: label,
            phases: [.init(phase, elapsed)],
            total: elapsed
        )
        TranscriptionTimingLog.logger.info("\(timing, privacy: .public)")
    }

    /// Уже скачанная и пригодная дорожка задачи, если она есть. `nil` и когда файла нет, и
    /// когда он не открывается — для вызывающего это одно и то же решение «качать заново»,
    /// поэтому разводить эти два случая типами здесь нечего.
    private func existingDownload(jobID: UUID) async -> YouTubeAudioDownload? {
        guard let directory = try? temporaryStorage.directory(for: jobID) else { return nil }
        let candidate = directory.appendingPathComponent(Self.audioFileName)
        guard fileManager.fileExists(atPath: candidate.path) else { return nil }
        guard case .supported(let duration, _) = await MediaProbe.probe(url: candidate) else {
            return nil
        }
        return YouTubeAudioDownload(fileURL: candidate, duration: duration)
    }

    // MARK: - Разбор ссылки — без сети, покрыто тестами без сети

    /// Достаёт 11-символьный videoID из типичных форм ссылки YouTube (`watch?v=`, `youtu.be/`,
    /// `/shorts/`, `/embed/`, `/live/`). Сам разбор живёт в `YouTubeLinkLogic` (Task 21) — этот
    /// метод только оборачивает его в `YouTubeAudioSourceError`, а не хранит вторую копию
    /// regexp, которая рано или поздно разъедется с той (анти-паттерн проекта). Своя копия, а не
    /// `Extraction.extractVideoID` из YouTubeKit — тот метод не входит в публичный API пакета.
    static func videoID(from url: URL) throws -> String {
        guard let id = YouTubeLinkLogic.videoID(from: url) else {
            throw YouTubeAudioSourceError.invalidLink
        }
        return id
    }

    // MARK: - Извлечение потока — сеть, не покрыто автотестами (см. отчёт задачи)

    /// Находит прямую ссылку на аудиодорожку без видео и заодно название ролика.
    ///
    /// Порядок предпочтения itag задаёт `YouTubeStreamLogic.preferredITags`: сначала 139
    /// (HE-AAC 48 kbps), потом 140 (AAC 128 kbps) — см. её doc-комментарий про то, почему
    /// лишний битрейт до модели всё равно не доезжает. Оба формата — DASH-m4a, который
    /// открывает `AVFoundation`.
    ///
    /// Название берётся после потоков, а не до: `metadata` у YouTubeKit читает те же
    /// `videoDetails`, что уже загружены запросом за потоками, поэтому второго обращения в
    /// сеть не будет. Его отказ не считается отказом загрузки — без названия строка просто
    /// останется подписана ссылкой.
    ///
    /// Единственное место файла, которое ходит в сеть через YouTubeKit; реальный видео-ID
    /// нужен, чтобы это проверить, поэтому автотестами не покрыто.
    private func resolveAudioStream(videoID: String) async throws -> (url: URL, title: String?) {
        let video = YouTube(videoID: videoID, methods: [.local])

        // `Stream` есть и в Foundation, и в YouTubeKit — без квалификации тип неоднозначен.
        let streams: [YouTubeKit.Stream]
        do {
            streams = try await video.streams
        } catch let error as YouTubeKitError {
            throw Self.map(error)
        } catch {
            throw YouTubeAudioSourceError.network(reason: String(describing: error))
        }

        guard
            let itag = YouTubeStreamLogic.firstAvailableITag(where: { streams.stream(withITag: $0) != nil }),
            let stream = streams.stream(withITag: itag)
        else {
            throw YouTubeAudioSourceError.noAudioStream
        }
        TranscriptionTimingLog.logger.info("youtube.stream: itag \(itag, privacy: .public)")

        return (stream.url, try? await video.metadata?.title)
    }

    /// Разводит отказы YouTubeKit по типизированным случаям (анти-паттерн проекта — не
    /// схлопывать разные сетевые/содержательные отказы в один общий исход).
    private static func map(_ error: YouTubeKitError) -> YouTubeAudioSourceError {
        switch error {
        case .videoUnavailable:
            return .videoUnavailable
        case .videoPrivate:
            return .videoPrivate
        case .videoAgeRestricted:
            return .ageRestricted
        case .liveStreamError:
            return .liveStream
        case .membersOnly:
            return .membersOnly
        case .videoRegionBlocked:
            return .regionBlocked
        case .recordingUnavailable, .maxRetriesExceeded, .htmlParseError, .extractError, .regexMatchError:
            return .extraction(reason: error.rawValue)
        }
    }

    // MARK: - Скачивание и проверка — без реальной сети, покрыто тестами на `file://`

    /// Скачивает `streamURL` во временный каталог задачи и проверяет результат через
    /// `MediaProbe` — тот же путь, что уже используется для локальных файлов, вместо
    /// собственной проверки через `AVURLAsset.duration` (Pitfall 1).
    ///
    /// Качает кусками по HTTP Range (`RangeDownloadLogic`): одиночный последовательный запрос
    /// `googlevideo` троттлит примерно до скорости воспроизведения — замер на живом видео дал
    /// 31 КБ/с, то есть пятнадцать минут звука ехали восемь минут при быстром канале.
    ///
    /// Куски идут последовательно, а не параллельно: троттлинг привязан к запросу, поэтому
    /// достаточно просто просить файл по частям, а параллельные соединения к одному
    /// `googlevideo`-адресу — прямой путь к тому, чтобы выглядеть скачивателем и получить 403.
    ///
    /// Отдельный метод от `downloadAudio(from:jobID:)` — единственная часть загрузки, которую
    /// можно проверить без реальной сети: `file://`-источники ходят тем же кодом, только
    /// коротким путём (`fetchWhole`), потому что Range к ним неприменим.
    func downloadAndProbe(
        streamURL: URL,
        destinationFileName: String,
        jobID: UUID,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> YouTubeAudioDownload {
        let directory = try temporaryStorage.directory(for: jobID)
        let destination = directory.appendingPathComponent(destinationFileName)

        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }

        let timer = PhaseTimer()
        let bytes: Int
        if streamURL.isFileURL {
            bytes = try await fetchWhole(streamURL, to: destination)
        } else {
            bytes = try await fetchInChunks(streamURL, to: destination, progress: progress)
        }
        logThroughput(bytes: bytes, elapsed: timer.elapsed)

        guard case .supported(let duration, _) = await MediaProbe.probe(url: destination) else {
            throw YouTubeAudioSourceError.damagedDownload
        }
        return YouTubeAudioDownload(fileURL: destination, duration: duration)
    }

    /// Прежний путь одним запросом: для `file://`, где Range неприменим, и для серверов,
    /// которые его игнорируют.
    private func fetchWhole(_ url: URL, to destination: URL) async throws -> Int {
        let downloadedLocation: URL
        let response: URLResponse
        do {
            (downloadedLocation, response) = try await urlSession.download(from: url)
        } catch {
            throw YouTubeAudioSourceError.network(reason: String(describing: error))
        }
        try Self.checkStatus(response)

        try fileManager.moveItem(at: downloadedLocation, to: destination)
        let attributes = try? fileManager.attributesOfItem(atPath: destination.path)
        return attributes?[.size] as? Int ?? 0
    }

    /// Кусками по Range, дописывая каждый в файл назначения. Сервер, ответивший `200` вместо
    /// `206`, Range проигнорировал — тогда в этом ответе уже лежит весь файл, и цикл на нём
    /// заканчивается.
    private func fetchInChunks(
        _ url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Int {
        fileManager.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var downloaded = 0
        var total: Int?

        while true {
            try Task.checkCancellation()

            var request = URLRequest(url: url)
            request.setValue(RangeDownloadLogic.rangeHeader(offset: downloaded), forHTTPHeaderField: "Range")

            let (data, response) = try await fetchChunk(request, offset: downloaded)
            try Self.checkStatus(response)

            try handle.write(contentsOf: data)
            downloaded += data.count

            if let http = response as? HTTPURLResponse {
                if let header = http.value(forHTTPHeaderField: "Content-Range") {
                    total = RangeDownloadLogic.totalBytes(fromContentRange: header) ?? total
                } else if http.statusCode == 200 {
                    // Range проигнорирован — весь файл пришёл этим же ответом.
                    break
                }
            }

            if let fraction = RangeDownloadLogic.progress(downloaded: downloaded, total: total) {
                progress(fraction)
            }
            if RangeDownloadLogic.isComplete(
                downloaded: downloaded,
                total: total,
                lastChunkWasEmpty: data.isEmpty
            ) {
                break
            }
        }
        return downloaded
    }

    /// Один кусок с повторами. Обрыв соединения на длинной загрузке — штатная ситуация, а не
    /// отказ: перезапросить нужно ровно этот кусок, уже записанное на диск остаётся годным,
    /// поэтому повтор безопасен — данные пишутся только после того, как кусок пришёл целиком.
    ///
    /// Отмена задачи повторов не переживает: `CancellationError` пробрасывается сразу, иначе
    /// нажатие «Cancel» ждало бы конца всех попыток.
    private func fetchChunk(_ request: URLRequest, offset: Int) async throws -> (Data, URLResponse) {
        var attempt = 1
        while true {
            do {
                return try await urlSession.data(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard RangeDownloadLogic.shouldRetry(attempt: attempt) else {
                    throw YouTubeAudioSourceError.network(reason: String(describing: error))
                }
                let line = "youtube.retry: offset \(offset), attempt \(attempt)"
                TranscriptionTimingLog.logger.info("\(line, privacy: .public)")
                try await Task.sleep(for: RangeDownloadLogic.retryDelay(attempt: attempt))
                attempt += 1
            }
        }
    }

    /// Успешный ли ответ. `206 Partial Content` для кусков так же нормален, как `200`.
    private static func checkStatus(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw YouTubeAudioSourceError.network(reason: "HTTP \(http.statusCode)")
        }
    }

    private func logThroughput(bytes: Int, elapsed: Duration) {
        guard let speed = RangeDownloadLogic.throughputKBps(bytes: bytes, duration: elapsed) else { return }
        let megabytes = Double(bytes) / 1024 / 1024
        let line = String(format: "youtube.bytes: %.1f MB | %.0f KB/s", megabytes, speed)
        TranscriptionTimingLog.logger.info("\(line, privacy: .public)")
    }
}
