import CoreML
import FluidAudio
import Foundation

/// Сеть нужна только для первой установки модели. Сам анализ читает локальный файл
/// и запускается с уже скачанными весами.
nonisolated struct FluidSpeakerAnalyzer: SpeakerAnalyzing {
    let directory: URL

    var installed: Bool {
        let folder = directory.appendingPathComponent("speaker-diarization", isDirectory: true)
        return ModelNames.OfflineDiarizer.requiredModels.allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    private func load() async throws -> OfflineDiarizerModels {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        return try await OfflineDiarizerModels.load(from: directory, configuration: configuration)
    }

    func install() async throws {
        _ = try await ModelDownloadScope.allowingNetwork { try await load() }
    }

    func analyze(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [VoiceInterval] {
        guard installed else { throw CocoaError(.fileNoSuchFile) }
        try Task.checkCancellation()
        let models = try await load()
        try Task.checkCancellation()
        // Вариант с URL декодирует звук на диск. В памяти нет второго буфера на весь созвон.
        let manager = OfflineDiarizerManager()
        manager.initialize(models: models)
        let result = try await manager.process(url) { completed, total in
            if completed.isMultiple(of: 10) || completed == total {
                progress(Double(completed) / Double(max(1, total)))
            }
        }
        try Task.checkCancellation()
        return result.segments.map {
            VoiceInterval(voice: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds),
                          embedding: result.speakerDatabase?[$0.speakerId] ?? [])
        }
    }
}
