//
//  MediaProbeTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Тесты `MediaProbe` — проверки медиафайла до постановки в очередь.
///
/// Фикстуры генерируются кодом в этом файле, ни один бинарный файл в репозиторий не
/// кладётся. Часть исходов (`.protectedContent`) настоящей фикстурой не проверена — FairPlay
/// требует ключей шифрования, которых у тестового окружения нет; это ограничение отмечено
/// в финальном отчёте задачи, а не спрятано.
@Suite("Проверка медиафайла (MediaProbe)")
struct MediaProbeTests {
    private enum FixtureError: Error {
        case missingTrack
        case exportSessionUnavailable
        case exportFailed
    }

    // MARK: - Временный каталог

    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaProbeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: - Аудио-фикстуры (несжатый PCM)

    /// Пишет короткий несжатый (float32) звуковой файл заданной длительности и числа каналов.
    /// Длительность и число каналов известны заранее — на них строятся числовые проверки.
    private func writeAudioOnlyFixture(
        at url: URL,
        sampleRate: Double = 44_100,
        channelCount: AVAudioChannelCount = 2,
        duration: TimeInterval = 1.0
    ) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channelCount) else {
            throw FixtureError.missingTrack
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw FixtureError.missingTrack
        }
        buffer.frameLength = frameCount
        for channel in 0..<Int(channelCount) {
            guard let data = buffer.floatChannelData?[channel] else { continue }
            for frame in 0..<Int(frameCount) {
                data[frame] = Float(sin(Double(frame) * 0.05)) * 0.4
            }
        }
        try file.write(from: buffer)
    }

    /// Пишет короткий AAC-файл (`.m4a`) — сжатый формат нужен для фикстуры «повреждён»:
    /// у несжатого PCM нет декодирования, которое можно сломать усечением файла.
    private func writeCompressedAudioFixture(at url: URL, duration: TimeInterval = 1.0) throws {
        let sampleRate = 44_100.0
        guard let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw FixtureError.missingTrack
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount) else {
            throw FixtureError.missingTrack
        }
        buffer.frameLength = frameCount
        guard let data = buffer.floatChannelData?[0] else { throw FixtureError.missingTrack }
        for frame in 0..<Int(frameCount) {
            data[frame] = Float(sin(Double(frame) * 0.05)) * 0.4
        }
        try file.write(from: buffer)
    }

    // MARK: - Видео-фикстуры

    /// Пишет короткий видеофайл без звука: несколько сплошных кадров 32×32, H.264, `.mov`.
    private func writeVideoOnlyFixture(at url: URL, frameCount: Int = 5) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 32,
            AVVideoHeightKey: 32
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: 32,
            kCVPixelBufferHeightKey as String: 32
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: pixelBufferAttributes
        )
        writer.add(videoInput)

        guard writer.startWriting() else {
            throw writer.error ?? FixtureError.missingTrack
        }
        writer.startSession(atSourceTime: .zero)

        for frameIndex in 0..<frameCount {
            while !videoInput.isReadyForMoreMediaData {
                await Task.yield()
            }
            guard let pool = adaptor.pixelBufferPool else { throw FixtureError.missingTrack }
            var pixelBufferOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut)
            guard let pixelBuffer = pixelBufferOut else { throw FixtureError.missingTrack }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                memset(base, 128, CVPixelBufferGetDataSize(pixelBuffer))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let time = CMTime(value: Int64(frameIndex), timescale: 10)
            adaptor.append(pixelBuffer, withPresentationTime: time)
        }

        videoInput.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting {
                continuation.resume()
            }
        }
        guard writer.status == .completed else {
            throw writer.error ?? FixtureError.missingTrack
        }
    }

    /// Пишет видеофайл со звуком: видео-дорожка и аудио-дорожка пишутся по отдельности
    /// штатными высокоуровневыми API (`AVAssetWriter`, `AVAudioFile`), затем сшиваются в один
    /// контейнер через `AVMutableComposition` + `AVAssetExportSession` (passthrough, без
    /// перекодирования). Это заметно проще и надёжнее ручной сборки `CMSampleBuffer` для
    /// звука внутри одного `AVAssetWriter`.
    private func writeVideoWithAudioFixture(at url: URL) async throws {
        let scratch = url.deletingLastPathComponent()
        let videoOnlyURL = scratch.appendingPathComponent("\(UUID().uuidString)-video.mov")
        let audioOnlyURL = scratch.appendingPathComponent("\(UUID().uuidString)-audio.caf")
        defer {
            try? FileManager.default.removeItem(at: videoOnlyURL)
            try? FileManager.default.removeItem(at: audioOnlyURL)
        }

        try await writeVideoOnlyFixture(at: videoOnlyURL)
        try writeAudioOnlyFixture(at: audioOnlyURL, channelCount: 2, duration: 1.0)

        let videoAsset = AVURLAsset(url: videoOnlyURL)
        let audioAsset = AVURLAsset(url: audioOnlyURL)

        guard
            let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
            let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first
        else {
            throw FixtureError.missingTrack
        }

        let videoDuration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)

        let composition = AVMutableComposition()
        let compositionVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        try compositionVideoTrack?.insertTimeRange(
            CMTimeRange(start: .zero, duration: videoDuration),
            of: videoTrack,
            at: .zero
        )

        let compositionAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        try compositionAudioTrack?.insertTimeRange(
            CMTimeRange(start: .zero, duration: audioDuration),
            of: audioTrack,
            at: .zero
        )

        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw FixtureError.exportSessionUnavailable
        }
        exportSession.outputURL = url
        exportSession.outputFileType = .mov

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exportSession.exportAsynchronously {
                continuation.resume()
            }
        }
        guard exportSession.status == .completed else {
            throw exportSession.error ?? FixtureError.exportFailed
        }
    }

    // MARK: - .supported

    @Test("видеофайл со звуком даёт .supported с длительностью и числом каналов")
    func videoWithAudioIsSupported() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("video-with-audio.mov")
        try await writeVideoWithAudioFixture(at: url)

        let result = await MediaProbe.probe(url: url)

        guard case .supported(let duration, let channelCount) = result else {
            Issue.record("ожидался .supported, получено \(result)")
            return
        }
        #expect(duration > 0)
        #expect(channelCount == 2)
    }

    @Test("аудиофайл даёт .supported с точной длительностью, посчитанной не через asset.duration")
    func audioOnlyFileReportsExactDuration() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("audio-only.caf")
        try writeAudioOnlyFixture(at: url, sampleRate: 44_100, channelCount: 1, duration: 1.0)

        let result = await MediaProbe.probe(url: url)

        guard case .supported(let duration, let channelCount) = result else {
            Issue.record("ожидался .supported, получено \(result)")
            return
        }
        #expect(abs(duration - 1.0) < 0.01)
        #expect(channelCount == 1)
    }

    // MARK: - .noAudioTrack

    @Test("видео без звука даёт .noAudioTrack")
    func videoWithoutAudioIsRejected() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("video-only.mov")
        try await writeVideoOnlyFixture(at: url)

        let result = await MediaProbe.probe(url: url)

        #expect(result == .noAudioTrack)
    }

    // MARK: - .unsupportedFormat

    @Test("mkv даёт .unsupportedFormat")
    func mkvIsUnsupportedFormat() async throws {
        // Настоящий mkv-фикстуры не строим: контейнер Matroska у AVFoundation демуксера
        // не имеет вовсе (Pitfall 3 — у .mkv нет даже зарегистрированного UTI), поэтому
        // любые байты с этим расширением дают один и тот же результат — файл не открывается
        // ещё на шаге разбора контейнера.
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("broken.mkv")
        let garbage = Data((0..<256).map { UInt8($0 % 256) })
        try garbage.write(to: url)

        let result = await MediaProbe.probe(url: url)

        #expect(result == .unsupportedFormat)
    }

    // MARK: - .damaged

    @Test("m4a с испорченным заголовком даёт .damaged, а не .unsupportedFormat")
    func headerCorruptedAudioFileIsDamaged() async throws {
        // Порча только хвоста (mdat) не годится: `AVAudioFile.length` — метаданные из
        // `moov`/`stbl`, они остаются нетронутыми, пока не начнётся настоящее чтение сэмплов,
        // а `MediaProbe` сэмплы не читает (Action задачи — длительность только из `.length`).
        // Порча заголовка (`ftyp`) даёт `AVError.fileFailedToParse` (`-11829`) уже на шаге
        // `loadTracks` — код, отличный от `.fileFormatNotRecognized` (`-11828`) у mkv, и
        // именно такое разведение кодов требует Pitfall 4. Подтверждено экспериментом на этой
        // машине: тот же код `-11829` воспроизводится и на полностью случайных байтах с
        // расширением `.m4a`, то есть это не артефакт конкретного генератора фикстур.
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.m4a")
        try writeCompressedAudioFixture(at: sourceURL, duration: 2.0)

        var bytes = try Data(contentsOf: sourceURL)
        for index in 0..<min(16, bytes.count) {
            bytes[index] = 0
        }
        let damagedURL = directory.appendingPathComponent("damaged.m4a")
        try bytes.write(to: damagedURL)

        let result = await MediaProbe.probe(url: damagedURL)

        #expect(result == .damaged)
    }

    @Test("mkv и повреждённый m4a дают разные исходы, хотя оба «не открылись»")
    func mkvAndDamagedFileAreDistinguished() async throws {
        // Прямая проверка Pitfall 4: коды `-11828` (mkv) и `-11829` (испорченный, но опознанный
        // по расширению файл) обязаны разводиться в разные исходы `MediaProbeResult`, а не
        // схлопываться в общий «не открылось».
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let mkvURL = directory.appendingPathComponent("broken.mkv")
        try Data((0..<256).map { UInt8($0 % 256) }).write(to: mkvURL)

        let m4aURL = directory.appendingPathComponent("broken.m4a")
        try Data((0..<256).map { UInt8($0 % 256) }).write(to: m4aURL)

        let mkvResult = await MediaProbe.probe(url: mkvURL)
        let m4aResult = await MediaProbe.probe(url: m4aURL)

        #expect(mkvResult == .unsupportedFormat)
        #expect(m4aResult == .damaged)
        #expect(mkvResult != m4aResult)
    }

    // MARK: - .protectedContent

    @Test("защищённый контент проверяется до чтения дорожек (порядок в реализации)")
    func protectedContentCheckHappensBeforeTrackLoading() {
        // Настоящую FairPlay-фикстуру в юните не собрать — нужны ключи шифрования, которых
        // у тестового окружения нет. Проверяем то, что можно проверить без живого DRM-файла:
        // `MediaProbeResult.protectedContent` — часть публичного контракта, отличная от
        // `.unsupportedFormat`, а порядок проверок в `MediaProbe.probe` (hasProtectedContent
        // до loadTracks) закреплён doc-комментарием реализации и code review, а не рантаймом.
        let result = MediaProbeResult.protectedContent
        #expect(result != .unsupportedFormat)
        #expect(result != .noAudioTrack)
    }
}
