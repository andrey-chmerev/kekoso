//
//  FolderWatcher.swift
//  Kekoso
//

import AppKit
import CoreServices
import Foundation
import os

/// Одно событие наблюдателя за папкой (R24 частично, R26) — узкая поверхность, за которой
/// скрыты подробности FSEvents. Сборка (`AppEnvironment`, Task 28) решает, что делать с каждым
/// случаем; сам наблюдатель в очередь `TranscriptionQueue` не лезет напрямую, тем же принципом,
/// что и `youtubeAudioSource` в `TranscriptionQueue` (см. её doc-комментарий про опциональные
/// зависимости за протоколами).
nonisolated enum FolderWatchEvent: Sendable, Equatable {
    /// Файл дописан и готов к постановке в очередь.
    case fileReady(URL)
    /// Наблюдение не может продолжаться — например, том с папкой отключился (AC26). Текст уже
    /// готов к показу пользователю, не требует дополнительного перевода причины.
    case unavailable(message: String)
}

/// Наблюдатель за папкой на FSEvents (R24 частично, R26).
///
/// Не `NSMetadataQuery`: тот зависит от индексации Spotlight, которая может быть выключена для
/// тома или ещё не завершена для только что скопированного файла — наблюдатель тогда узнавал бы
/// о новых файлах с задержкой или не узнавал вовсе (research.md, обоснование выбора FSEvents).
///
/// Сам класс — грязная обёртка: разбор события в решение делает чистая `FolderWatchLogic`, этот
/// тип только читает диск (имя, размер) и зовёт её; это то же разделение, что `AudioDeviceWatcher`
/// держит с `AudioDeviceWatcherLogic`.
///
/// Живёт вне изоляции актора: колбэк FSEventStream и таймер опроса приходят на выделенной
/// `queue`, а не на `MainActor`, и всё мутируемое состояние (`pathStates`, `lastEventID`,
/// `stream`, `pollTimer`) читается и пишется только на ней — либо в `init`/`deinit`, когда
/// никакой другой код ещё/уже не может обратиться к `self`.
///
/// Решения отдаются наружу через `events: AsyncStream<FolderWatchEvent>` — тем же приёмом, что
/// `AudioDeviceWatcher.updates`.
nonisolated final class FolderWatcher: @unchecked Sendable {
    private let folderURL: URL
    private let fileManager: FileManager
    private let queue: DispatchQueue
    /// Список форматов считается один раз на наблюдателя, а не на каждую проверку размера:
    /// `SupportedMediaTypes.extensions` — вычисляемое свойство, а `evaluate(path:)` зовётся
    /// таймером опроса по каждому отслеживаемому файлу дважды в секунду.
    private let supportedExtensions: [String] = SupportedMediaTypes.extensions
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "folder-watcher")

    private var continuation: AsyncStream<FolderWatchEvent>.Continuation?
    private var pathStates: [String: FolderWatchLogic.PathState] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var stream: FSEventStreamRef?
    private var wakeObserver: NSObjectProtocol?
    private var hasReportedUnavailable = false

    /// Последний обработанный `eventId` FSEvents (Research Flags: поведение при sleep/wake не
    /// подтверждено). Хранится, чтобы перезапуск потока после пробуждения начинался не «с этого
    /// момента» (`kFSEventStreamEventIdSinceNow`), а с точки, докуда наблюдатель точно дошёл —
    /// иначе события, случившиеся во время сна, были бы потеряны безвозвратно.
    private var lastEventID: FSEventStreamEventId

    /// Поток решений: `.fileReady`, когда файл дописан, `.unavailable`, когда папка стала
    /// недоступна (диск отключён, папку удалили или переименовали).
    let events: AsyncStream<FolderWatchEvent>

    init(
        folderURL: URL,
        fileManager: FileManager = .default,
        queue: DispatchQueue = DispatchQueue(label: "app.kekoso.Kekoso.folder-watcher")
    ) {
        self.folderURL = folderURL
        self.fileManager = fileManager
        self.queue = queue
        self.lastEventID = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)

        var capturedContinuation: AsyncStream<FolderWatchEvent>.Continuation?
        events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation

        // Полный скан перед стартом потока (R27 соседней Task 24 полагается на то, что здесь
        // ничего не обработанное на диске не пропущено с самого запуска) — на том же принципе,
        // что и скан после пробуждения ниже.
        queue.async { [weak self] in
            self?.performFullScan()
            self?.startStream()
        }
        observeWake()
    }

    deinit {
        // К моменту `deinit` других держателей `self` уже нет, поэтому обращение к состоянию
        // `queue` напрямую, а не через неё, безопасно: конкурентного доступа быть не может —
        // конкурировать с этим кодом уже некому. `queue.sync` здесь дал бы дедлок, если `deinit`
        // сам вызван изнутри блока, запланированного на `queue`.
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        pollTimer?.cancel()
        stopStream()
        continuation?.finish()
    }

    // MARK: - Полный скан (старт и пробуждение)

    /// Перечисляет папку целиком и прогоняет каждый файл через `FolderWatchLogic.decide` —
    /// подметает то, что FSEvents мог пропустить (запуск до создания потока, сон системы).
    /// Недоступность папки на момент скана — тот же отказ, что и пропажа тома во время слежения.
    private func performFullScan() {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: folderURL.path) else {
            reportUnavailable()
            return
        }
        for name in entries {
            evaluate(path: folderURL.appendingPathComponent(name).path)
        }
    }

    // MARK: - Поток FSEvents

    private func startStream() {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let pathsToWatch = [folderURL.path] as CFArray
        // `.fileEvents` — события на уровне отдельных файлов, а не только каталогов, иначе
        // решение «дописан ли файл» пришлось бы принимать по событиям каталога-родителя.
        // `.watchRoot` — обязательное условие получения `.rootChanged` (AC26: отключение тома).
        // `.useCFTypes` — пути в колбэке приходят как `CFArray` строк, а не C-массив char*,
        // что снимает необходимость небезопасного разбора буфера указателей.
        let flags: FSEventStreamCreateFlags = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagUseCFTypes
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            Self.eventCallback,
            &context,
            pathsToWatch,
            lastEventID,
            0.3,
            flags
        ) else {
            logger.error("FSEventStreamCreate failed for \(self.folderURL.path, privacy: .public)")
            reportUnavailable()
            return
        }

        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    private func stopStream() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// Колбэк FSEventStream. `clientCallBackInfo` несёт `Unmanaged`-указатель на `self`,
    /// переданный через `FSEventStreamContext.info` при создании потока в `startStream()`.
    /// Выполняется на `queue` (см. `FSEventStreamSetDispatchQueue`), поэтому дальнейшая работа
    /// с `pathStates`/`lastEventID` внутри `handleEvents` безопасна без дополнительной блокировки.
    private static let eventCallback: FSEventStreamCallback = { _, info, count, rawPaths, rawFlags, rawIDs in
        guard let info else { return }
        let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()

        let pathsArray = unsafeBitCast(rawPaths, to: CFArray.self)
        guard let paths = pathsArray as? [String] else { return }
        let flags = Array(UnsafeBufferPointer(start: rawFlags, count: count))
        let ids = Array(UnsafeBufferPointer(start: rawIDs, count: count))

        watcher.handleEvents(paths: paths, flags: flags, ids: ids)
    }

    private func handleEvents(paths: [String], flags: [FSEventStreamEventFlags], ids: [FSEventStreamEventId]) {
        if let maxID = ids.max() {
            lastEventID = maxID
        }

        let rootChangedFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)
        if flags.contains(where: { $0 & rootChangedFlag != 0 }) {
            // Путь к наблюдаемому каталогу изменился на всём протяжении — переименование
            // родителя, удаление или размонтирование тома, на котором лежит папка (AC26).
            reportUnavailable()
            return
        }

        for path in FolderWatchLogic.deduplicatedPaths(paths) {
            evaluate(path: path)
        }
    }

    // MARK: - Опрос стабилизации размера

    /// FSEvents не даёт отдельного события «размер снова не изменился» — стабилизацию
    /// приходится домерять таймером, который живёт, пока есть хотя бы один отслеживаемый файл,
    /// и сам себя останавливает, когда таких не остаётся.
    private func ensurePolling() {
        guard pollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + FolderWatchLogic.pollInterval, repeating: FolderWatchLogic.pollInterval)
        timer.setEventHandler { [weak self] in self?.pollTrackedPaths() }
        timer.resume()
        pollTimer = timer
    }

    private func pollTrackedPaths() {
        let trackedPaths = pathStates.compactMap { path, state -> String? in
            if case .tracking = state { return path }
            return nil
        }
        guard !trackedPaths.isEmpty else {
            pollTimer?.cancel()
            pollTimer = nil
            return
        }
        for path in trackedPaths {
            evaluate(path: path)
        }
    }

    // MARK: - Решение по одному пути

    private func evaluate(path: String) {
        guard let attributes = try? fileManager.attributesOfItem(atPath: path) else {
            // Файл исчез между событием и проверкой (например, временный файл переименован в
            // финальное имя загрузчиком) — состояние по старому пути больше не нужно.
            pathStates.removeValue(forKey: path)
            return
        }
        guard (attributes[.type] as? FileAttributeType) != .typeDirectory else {
            return
        }
        guard let size = attributes[.size] as? UInt64 else {
            return
        }

        let filename = (path as NSString).lastPathComponent
        let decision = FolderWatchLogic.decide(
            filename: filename,
            size: size,
            state: pathStates[path],
            supportedExtensions: supportedExtensions
        )
        apply(decision, path: path)
    }

    private func apply(_ decision: FolderWatchLogic.Decision, path: String) {
        switch decision {
        case .ignore:
            break
        case .keepTracking(let state):
            pathStates[path] = state
            ensurePolling()
        case .enqueue(let state):
            pathStates[path] = state
            continuation?.yield(.fileReady(URL(fileURLWithPath: path)))
        }
    }

    // MARK: - Недоступность папки

    private func reportUnavailable() {
        guard !hasReportedUnavailable else { return }
        hasReportedUnavailable = true

        let message = Localized.text("""
            The watched folder “\(folderURL.lastPathComponent)” is unavailable. \
            It may have been disconnected, deleted, or moved.
            """)
        logger.error("folder watcher unavailable: \(self.folderURL.path, privacy: .public)")
        continuation?.yield(.unavailable(message: message))

        pollTimer?.cancel()
        pollTimer = nil
        stopStream()
    }

    // MARK: - Пробуждение системы

    /// Поведение FSEvents во время сна не подтверждено (research.md Research Flags) — вместо
    /// того чтобы полагаться на недокументированное поведение, поток на пробуждении
    /// пересоздаётся с сохранённого `lastEventID` (не теряет историю) и дополнительно
    /// перепроверяется полным сканом (не полагается только на историю FSEvents).
    private func observeWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in
                self?.handleWake()
            }
        }
    }

    private func handleWake() {
        guard !hasReportedUnavailable else { return }
        stopStream()
        performFullScan()
        startStream()
    }
}
