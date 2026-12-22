import Foundation

/// Звук нужен и распознавателю, и разделению голосов. Оба читают один WAV
/// из временного каталога задачи, исходный файл остаётся источником в истории.
nonisolated enum FFmpegAudio {
    static func extract(from source: URL, in directory: URL) async throws -> URL {
        try Task.checkCancellation()
        guard source.isFileURL,
              (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw TranscriptionQueueRunError.mediaRejected(Localized.text("The file appears to be damaged."))
        }
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "ffmpeg") else {
            throw TranscriptionQueueRunError.mediaRejected(Localized.text("This file format is not supported."))
        }

        // При паузе предыдущий запуск мог успеть завершить извлечение. Не используем
        // его результат повторно: к моменту возобновления исходник мог измениться.
        let output = directory.appendingPathComponent("decoded.wav")
        if FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.removeItem(at: output)
        }

        // Анонимный файл не переполнит буфер Pipe на длинном потоке ошибок.
        // В интерфейс и логи не попадают пути и метаданные из stderr.
        let diagnostics = directory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: diagnostics, options: .withoutOverwriting)
        let errors = try FileHandle(forUpdating: diagnostics)
        defer { try? errors.close() }
        try FileManager.default.removeItem(at: diagnostics)

        let process = Process()
        process.executableURL = executable
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.arguments = [
            "-nostdin", "-hide_banner", "-loglevel", "error", "-n", "-xerror",
            "-protocol_whitelist", "file", "-threads", "1", "-i", source.path,
            "-map", "0:a:0", "-vn", "-sn", "-dn", "-map_metadata", "-1", "-map_chapters", "-1",
            "-filter_threads", "1", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
            "-abort_on", "empty_output", "-f", "wav", output.path
        ]

        do {
            try await run(process)
            guard process.terminationStatus == 0 else {
                try errors.seek(toOffset: 0)
                let bytes = try errors.read(upToCount: 8192) ?? Data()
                let detail = String(data: bytes, encoding: .utf8) ?? ""
                if detail.contains("matches no streams") {
                    throw TranscriptionQueueRunError.mediaRejected(Localized.text("The file has no audio track."))
                }
                if detail.contains("No space left on device") {
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                throw TranscriptionQueueRunError.mediaRejected(
                    Localized.text("The audio track is damaged or uses an unsupported codec.")
                )
            }
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// Отмена должна остановить и дочерний процесс. Ждём фактического выхода
    /// перед очисткой каталога или повторным запуском задачи после диктовки.
    static func run(_ process: Process) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in continuation.resume() }
                do {
                    try Task.checkCancellation()
                    try process.run()
                    if Task.isCancelled, process.isRunning { process.terminate() }
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
    }
}
