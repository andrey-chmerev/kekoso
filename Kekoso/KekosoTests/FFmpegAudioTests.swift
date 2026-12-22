import AVFoundation
import Foundation
import Testing
@testable import Kekoso

@Suite("Импорт медиа через встроенный FFmpeg", .serialized)
struct FFmpegAudioTests {
    @Test("Выбор, перетаскивание, Services и наблюдатель принимают одинаковые расширения",
          arguments: ["webm", "mkv", "avi", "flac", "wma", "ogv"])
    func supported(_ ext: String) {
        let url = URL(fileURLWithPath: "/tmp/имя с пробелами." + ext.uppercased())
        #expect(SupportedMediaTypes.types.contains { $0.tags[.filenameExtension]?.contains(ext) == true })
        #expect(TranscribeViewLogic.evaluate([url]).accepted == [url])
        #expect(TranscribeServiceLogic.supportedFileURLs(from: [url]) == [url])
        #expect(FolderWatchLogic.isSupportedMedia(url.lastPathComponent))
        let symbol = ["wma", "flac"].contains(ext) ? "waveform" : "film"
        #expect(TranscribeViewLogic.sourceSymbol(for: .file(url)) == symbol)
    }

    @Test("Вспомогательный процесс и лицензия входят в приложение")
    func bundled() throws {
        let path = try #require(Bundle.main.url(forAuxiliaryExecutable: "ffmpeg"))
        #expect(FileManager.default.isExecutableFile(atPath: path.path))
        #expect(Bundle.main.url(forResource: "FFmpeg-LICENSE", withExtension: "txt") != nil)
    }

    @Test("Finder и системная служба зарегистрированы для шести форматов")
    func finder() throws {
        let bundle = Bundle.main
        let types = try #require(bundle.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
        let services = try #require(bundle.infoDictionary?["NSServices"] as? [[String: Any]])
        let files = try #require(types.first?["LSItemContentTypes"] as? [String])
        let inputs = try #require(services.first?["NSSendFileTypes"] as? [String])
        let expected = ["org.webmproject.webm", "org.matroska.mkv", "public.avi", "org.xiph.flac",
                        "com.microsoft.windows-media-wma", "org.xiph.ogv"]
        #expect(Set(files).isSuperset(of: expected))
        #expect(Set(inputs).isSuperset(of: expected))
    }

    @Test("Повреждённый WebM не оставляет пустого WAV и не останавливает очередь")
    func damaged() async throws {
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("broken.webm")
        try Data("broken".utf8).write(to: source)
        let next = root.appendingPathComponent("good.caf")
        try writeAudioFixture(at: next)
        let queue = makeEnvironment(directory: root, transcriber: FormatTranscriber()).queue
        let first = try #require(queue.enqueue(.file(source)))
        let second = try #require(queue.enqueue(.file(next)))
        await waitUntil { queue.completionResults[second.id] != nil }
        guard case .failed(let reason) = queue.completionResults[first.id] else {
            Issue.record("Повреждённый WebM должен заканчиваться ошибкой")
            return
        }
        #expect(reason == Localized.text("The audio track is damaged or uses an unsupported codec."))
        #expect(queue.jobs.last(where: { $0.id == second.id })?.state == .done)
        let temp = root.appendingPathComponent("tmp-media/" + first.id.uuidString)
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }

    @Test("При отмене очередь дожидается остановки дочернего процесса")
    func cancellation() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["10"]
        let task = Task { try await FFmpegAudio.run(process) }
        await waitUntil(timeout: 3) { process.isRunning }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!process.isRunning)
    }

    // Полный FFmpeg используется только при создании фикстур. Встроенный в приложение
    // двоичный файл умеет лишь декодировать эти форматы, кодировать их не требуется.
    private nonisolated static let encoder = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")

    @Test("Реальные контейнеры, канал со звуком справа, таймкоды и очистка",
          .enabled(if: FileManager.default.isExecutableFile(atPath: encoder.path)),
          arguments: ["webm", "mkv", "avi", "flac", "wma", "ogv"])
    func conversion(_ ext: String) async throws {
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Тест №1." + ext)
        let codecs = ["webm": "libopus", "mkv": "aac", "avi": "pcm_s16le",
                      "flac": "flac", "wma": "wmav2", "ogv": "vorbis"]
        let codec = try #require(codecs[ext])
        try generate(["-f", "lavfi", "-i", "aevalsrc=0|0.3*sin(440*2*PI*t):s=48000:d=1",
                      "-c:a", codec, "-strict", "experimental"], to: source)
        let original = try Data(contentsOf: source)
        let env = makeEnvironment(directory: root, transcriber: FormatTranscriber())
        let job = try #require(env.queue.enqueue(.file(source)))
        await waitUntil { env.queue.completionResults[job.id] != nil }
        #expect(env.queue.jobs.first?.state == .done)
        let record = try #require(env.transcriptStore.readAll().first)
        #expect(record.source == .file(path: source.path))
        #expect(abs(record.duration - 1) < 0.1)
        #expect(record.segments.first?.startTime == 0.2)
        #expect(try Data(contentsOf: source) == original)
        let temp = root.appendingPathComponent("tmp-media/" + job.id.uuidString)
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }

    @Test("Видео без аудиодорожки получает отдельную ошибку",
          .enabled(if: FileManager.default.isExecutableFile(atPath: encoder.path)))
    func noAudio() async throws {
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let video = root.appendingPathComponent("video.avi")
        try generate(["-f", "lavfi", "-i", "color=s=64x64:d=0.2", "-c:v", "mpeg4"], to: video)
        let noTrack = TranscriptionQueueRunError.mediaRejected(Localized.text("The file has no audio track."))
        await #expect(throws: noTrack) {
            _ = try await FFmpegAudio.extract(from: video, in: root)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["video.avi"])
    }

    @Test("Если дорожек несколько, извлекается первая и звук не смешивается со второй",
          .enabled(if: FileManager.default.isExecutableFile(atPath: encoder.path)))
    func multipleTracks() async throws {
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let video = root.appendingPathComponent("tracks.mkv")
        try generate(["-f", "lavfi", "-i", "sine=d=1", "-f", "lavfi", "-i", "sine=d=2",
                      "-map", "0:a", "-map", "1:a", "-c:a", "flac", "-disposition:a:1", "default"], to: video)
        let audio = try await FFmpegAudio.extract(from: video, in: root)
        let file = try AVAudioFile(forReading: audio)
        #expect(file.length == 16_000)
    }

    private func generate(_ arguments: [String], to output: URL) throws {
        let process = Process()
        process.executableURL = Self.encoder
        process.arguments = ["-nostdin", "-loglevel", "error"] + arguments + [output.path]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }
}

private struct FormatTranscriber: FileTranscribing {
    func transcribe(fileAt url: URL, language: ASRLanguage?,
                    progress: @escaping (Double) -> Void) async throws -> Transcript {
        if url.pathExtension != "caf" {
            let audio = try AVAudioFile(forReading: url)
            #expect(url.pathExtension == "wav")
            #expect(audio.fileFormat.sampleRate == 16_000)
            #expect(audio.fileFormat.channelCount == 1)
            let energies = try MediaProbe.channelEnergies(url: url)
            #expect(energies.contains { $0 > 0 })
        }
        return Transcript(text: "тест", segments: [Segment(text: "тест", startTime: 0.2, endTime: 0.7)])
    }
}
