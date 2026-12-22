//
//  MCPLibraryToolsTestSupport.swift
//  KekosoTests
//

import FluidAudio
import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

// Фейки для `MCPLibraryToolsTests.swift`, вынесенные отдельным файлом по образцу
// `TranscriptionQueueTestSupport.swift`/`DictationCoordinatorTestSupport.swift`: сьют,
// разросшийся до вложенной сериализации доступа к `ModelDownloadScope`
// (`GlobalOfflineModeGate.shared.withExclusiveAccess`), иначе перешагнул бы порог `file_length`
// (`swiftlint`, 500 строк) — сьют остаётся списком проверок, а не наполовину стендом.

/// Подставное хранилище словаря в памяти — тот же приём, что `VocabularyEditorTests.StubStore`:
/// нужен настоящий `VocabularyEditor` поверх него, чтобы доказать, что MCP-обработчик не
/// дублирует его сигнал перечитывания (см. `vocabularyAddSignalsDictationExactlyOnce`).
final class StubVocabularyStore: VocabularyStoring, @unchecked Sendable {
    var storage: [VocabularyEntry] = []

    func load() throws -> VocabularyLoad { VocabularyLoad(entries: storage) }
    func replaceAll(_ entries: [VocabularyEntry]) throws { storage = entries }
}

/// Фейк `VocabularyEditing` для тестов, которым важна только форма ответа `MCPLibraryTools`
/// (список, термин, большой словарь) — без сборки настоящего хранилища на диске.
@MainActor
final class MCPLibraryToolsFakeVocabularyEditor: VocabularyEditing {
    var entriesToReturn: [VocabularyEntry] = []
    /// Подменяет исход `add(word:replacement:)` целиком — нужен тестам уведомления REV-8,
    /// которым важно различить `added`/`updated`/`unchanged`, а не только форму ответа.
    var outcomeOverride: VocabularyMergeOutcome?

    func add(word: String, replacement: String) throws -> VocabularyMergeOutcome {
        if let outcomeOverride { return outcomeOverride }
        return VocabularyLogic.MergeOutcome(
            entries: entriesToReturn + [VocabularyEntry(word: word, replacement: replacement)],
            added: 1, updated: 0, unchanged: 0, skipped: []
        )
    }

    func remove(word: String) throws {}

    func list() throws -> [VocabularyEntry] { entriesToReturn }
}

/// Шпион `MCPVocabularyChangeNotifying` (REV-8) — только собирает доставленные строки, без
/// живого `UNUserNotificationCenter`: доставка и гейт на разрешение уже проверены доком-приёмом
/// `RecordingNoticeNotifier`, который эту работу и делает в проде; здесь важно лишь то, что
/// `MCPLibraryTools` зовёт протокол ровно тогда и с тем текстом, что предписывает REV-8.
@MainActor
final class SpyVocabularyChangeNotifier: MCPVocabularyChangeNotifying {
    private(set) var delivered: [String] = []

    func deliver(_ text: String) {
        delivered.append(text)
    }
}

/// Фейк `ModelStore` — `nonisolated`/`@unchecked Sendable` по тому же образцу, что
/// `SpyModelInstalling` в `ModelStoreTests.swift`: `download(_:progress:)` вызывается из
/// нонизолированного асинхронного контекста, и его наблюдаемое состояние (счётчики,
/// `offlineModeDuringDownload`) читается и пишется под замком.
nonisolated final class MCPLibraryToolsFakeModelStore: ModelStore, @unchecked Sendable {
    private let lock = NSLock()
    private let installedSnapshot: [ModelDescriptor]

    var downloadError: Error?
    var progressFrames: [Kekoso.DownloadProgress] = [Kekoso.DownloadProgress(phase: .listing, fractionCompleted: 0)]
    private(set) var offlineModeDuringDownload: Bool?

    init(installed: [ModelDescriptor] = []) {
        installedSnapshot = installed
    }

    func installedModels() -> [ModelDescriptor] { installedSnapshot }

    func download(_ model: ModelDescriptor, progress: @escaping (Kekoso.DownloadProgress) -> Void) async throws {
        lock.lock()
        // Снимок офлайн-флага ровно в момент, когда установщик реально начал бы качать
        // байты — тот факт, который доказывает, что вызов уже идёт внутри
        // `ModelDownloadScope.allowingNetwork` (см. doc-комментарий `modelInstallRunsInsideAllowingNetworkScope`).
        offlineModeDuringDownload = ModelHub.offlineMode
        let error = downloadError
        let frames = progressFrames
        lock.unlock()

        if let error { throw error }
        for frame in frames {
            progress(frame)
        }
    }

    func verify(_ model: ModelDescriptor) throws {}
    func remove(_ model: ModelDescriptor) throws {}
}

/// Модель `ModelStore.download`, уважающая отмену `Task`, — тем же приёмом, каким настоящий
/// `AsrModels.download`/`ModelHub.download` из FluidAudio уже уважает её сам:
/// `FileDownloader.streamDownload` внутри пакета оборачивает файловый `URLSessionDataTask` в
/// `withTaskCancellationHandler` и рвёт соединение по `onCancel`, а не игнорирует отмену до
/// конца загрузки (см. doc-комментарий `runModelInstall`, REV-7). Здесь это воспроизведено без
/// сети: пока `Task` не отменена, эмулирует идущую загрузку опросом `Task.isCancelled` вместо
/// угаданной паузы (тот же приём, что `GatedStubTranscriber` в `MCPTranscriptionToolsTestSupport.swift`),
/// а как только отмена происходит — прекращает ждать и бросает `CancellationError` через
/// `Task.checkCancellation()`, ровно ту же ошибку, какую `runModelInstall` теперь ловит
/// отдельной веткой (REV-7), а не общим «не удалось» с текстом обрыва связи.
final class CancellationAwareModelStore: ModelStore, @unchecked Sendable {
    private let lock = NSLock()
    private var startedFlag = false

    /// Наступила ли загрузка — тест ждёт этот флаг перед тем, как отменить объемлющий `Task`:
    /// без него отмена могла бы случиться раньше, чем `download(_:progress:)` вообще
    /// вызвался, и проверяла бы не то, что задумано (см. `waitUntil` в `TranscriptionQueueTestSupport.swift`).
    var downloadStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return startedFlag
    }

    func installedModels() -> [ModelDescriptor] { [] }

    func download(_ model: ModelDescriptor, progress: @escaping (Kekoso.DownloadProgress) -> Void) async throws {
        lock.lock()
        startedFlag = true
        lock.unlock()

        while !Task.isCancelled {
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        try Task.checkCancellation()
    }

    func verify(_ model: ModelDescriptor) throws {}
    func remove(_ model: ModelDescriptor) throws {}
}

/// Собирает кадры прогресса под замком — `progress` уходит в `run(_:progress:)` как
/// `@Sendable`-замыкание, и захватываемый им объект обязан быть потокобезопасным сам.
final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var frames: [MCPWireProgress] = []

    func record(_ frame: MCPWireProgress) {
        lock.lock()
        defer { lock.unlock() }
        frames.append(frame)
    }
}
