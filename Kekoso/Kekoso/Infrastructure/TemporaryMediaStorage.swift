//
//  TemporaryMediaStorage.swift
//  Kekoso
//

import Foundation
import os

/// Узкая поверхность хранения временных медиафайлов обработки, видимая наружу — по образцу
/// `FileTranscriptStoring`/`TranscriptionQueueStoring`. Конкретный путь на диске остаётся
/// деталью реализации (`TemporaryMediaStorage`).
///
/// Существует для Pitfall 24 (research.md): disk-backed путь FluidAudio пишет временный WAV
/// и требует явного `cleanup()`, а будущая загрузка ссылки YouTube (R31, Task 19) точно так же
/// оставит скачанную аудиодорожку на диске, если её никто не уберёт. Оба будущих producer'а
/// кладут свои временные файлы в каталог, полученный через `directory(for:)`, — тогда любой
/// из них убирается одним и тем же вызовом `cleanup(for:)`, без знания о том, что именно внутри.
nonisolated protocol TemporaryMediaStoring: Sendable {
    /// Каталог для временных файлов конкретной задачи — создаётся при первом обращении, если
    /// его ещё нет. Только содержимое каталога, отданного этим методом для данного `jobID`,
    /// убирается `cleanup(for: jobID)` — на файлы вне него уборка не распространяется.
    func directory(for jobID: UUID) throws -> URL

    /// Убирает временные файлы одной задачи — по завершении, отмене или ошибке (R31, AC28).
    /// Если каталог задачи не создавался (задача не писала временных файлов), это no-op.
    func cleanup(for jobID: UUID)

    /// Убирает всё содержимое хранилища разом — используется в двух точках жизненного цикла
    /// (R31, AC28): при выходе из приложения (посреди обработки temp-файлы активной задачи
    /// всё равно должны исчезнуть) и один раз при запуске, чтобы подмести остатки от сеанса,
    /// прерванного аварийным завершением процесса (тогда о самом факте прошлой задачи ничего
    /// уже не известно, кроме того, что что-то могло остаться).
    func cleanupAll()
}

/// Хранилище временных медиафайлов обработки на диске — отдельный каталог от
/// `FileTranscriptStore`/`TranscriptionQueueStore` (те лежат в Application Support и обязаны
/// пережить перезапуск), а не рядом с ними: временные файлы по определению не несут ценности
/// после того, как задача их породившая завершилась, и складывать их в тот же каталог, что и
/// данные пользователя, значило бы держать мусор рядом с тем, что нельзя терять по ошибке.
///
/// Путь по умолчанию — под `NSTemporaryDirectory()` (тот же `/var/folders`, куда уже пишет
/// disk-backed путь FluidAudio, см. Pitfall 24), не под Application Support.
nonisolated struct TemporaryMediaStorage: TemporaryMediaStoring {
    /// `nonisolated(unsafe)` — по той же причине, что и у `ModelStorage.fileManager`:
    /// `FileManager` не `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    private nonisolated(unsafe) let fileManager: FileManager
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "temporary-media")

    /// Каталог, за пределы которого уборка не выходит ни при каких обстоятельствах.
    let baseDirectory: URL

    /// Путь по умолчанию: `NSTemporaryDirectory()/<bundleID>/tmp-media`.
    init(fileManager: FileManager = .default) {
        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        self.fileManager = fileManager
        self.baseDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("tmp-media", isDirectory: true)
    }

    /// Каталог задан явно (для тестов на временном каталоге).
    init(baseDirectory: URL, fileManager: FileManager = .default) {
        self.baseDirectory = baseDirectory
        self.fileManager = fileManager
    }

    func directory(for jobID: UUID) throws -> URL {
        let directory = jobDirectory(for: jobID)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func cleanup(for jobID: UUID) {
        remove(jobDirectory(for: jobID))
    }

    func cleanupAll() {
        remove(baseDirectory)
    }

    private func jobDirectory(for jobID: UUID) -> URL {
        baseDirectory.appendingPathComponent(jobID.uuidString, isDirectory: true)
    }

    /// Общий путь удаления `cleanup`/`cleanupAll`. Не `try?`: сбой удаления не должен молча
    /// сойти за успех — он записывается в лог, а не проглатывается, хотя и не пробрасывается
    /// наверх (вызывающая очередь не должна проваливать уже готовую или уже отменённую задачу
    /// из-за того, что её temp-файлы не удалось убрать).
    private func remove(_ url: URL) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            let message = "failed to remove temporary media at \(url.path): \(String(describing: error))"
            logger.error("\(message, privacy: .public)")
        }
    }
}
