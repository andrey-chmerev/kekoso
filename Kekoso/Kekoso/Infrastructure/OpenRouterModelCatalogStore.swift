//
//  OpenRouterModelCatalogStore.swift
//  Kekoso
//

import Foundation

/// Чистая логика свежести кэша каталога моделей — TTL и форма снимка на диске, без файлового
/// ввода-вывода и без сети, чтобы решение "нужен ли новый запрос" проверялось тестами без
/// временных файлов и фейка `OpenRouterAPI`.
nonisolated enum ModelCatalogCacheLogic {
    /// Час — тот же порядок, что у частоты открытия раздела «Перевод»: каталог не обязан быть
    /// секундно-точным, а лишняя сеть на каждый показ настроек не нужна (research.md,
    /// «Кэш каталога»).
    static let ttl: TimeInterval = 3600

    /// Снимок свежий, если с момента сохранения прошло меньше `ttl`. Строгое `<`, а не `<=` —
    /// снимок ровно на границе `ttl` уже протух и требует сети, а не «ещё немного свежий».
    static func isFresh(savedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(savedAt) < ttl
    }

    /// Снимок каталога на диске — момент сохранения и сам список моделей.
    nonisolated struct Snapshot: Codable, Equatable {
        let savedAt: Date
        let models: [OpenRouterModel]
    }
}

/// Каталог Application Support недоступен — тот же случай, что и у
/// `TranscriptHistoryError.baseDirectoryUnavailable`, но отдельный тип: этот файл не должен
/// нести зависимость от типа ошибок чужого хранилища ради одного совпадающего по смыслу случая.
nonisolated enum ModelCatalogCacheError: Error, Equatable {
    case baseDirectoryUnavailable
}

/// Каталог моделей OpenRouter с кэшем на диске (R6, AC11). Сеть — только при открытии раздела
/// «Перевод» и при протухании кэша: `load(apiKey:)` **никогда не бросает** — каталог удобство
/// пикера моделей, не зависимость (research.md, «Ключевые решения»: «Разрешения из каталога
/// нет: каталог — удобство, не зависимость»), поэтому любой сбой (сеть упала, диск недоступен,
/// файл повреждён) вырождается в лучший известный список, а в худшем случае — в пустой.
///
/// Единственное мутируемое состояние — `memoizedSnapshot`, разобранный снимок каталога в памяти
/// под `NSLock` (`@unchecked Sendable`): без него `cachedSupportedParameters` перечитывал и
/// разбирал JSON с диска перед **каждой** попыткой перевода, причём синхронно на том акторе,
/// откуда его позвали, — то есть на главном (REV-7-класс дефекта, найден ре-ревью REV-3).
/// Дисковые чтение и запись уходят в `Task.detached`: класс `nonisolated`, и без явного
/// хопа `async`-функция продолжила бы выполняться в контексте вызывающего `@MainActor`.
nonisolated final class OpenRouterModelCatalogStore: @unchecked Sendable {
    private let api: any OpenRouterAPI
    private let fileURL: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var memoizedSnapshot: ModelCatalogCacheLogic.Snapshot?

    /// `now` — параметр, а не `Date()` внутри логики: свежесть кэша (границы TTL) обязана
    /// проверяться тестами без реальных часов, по тому же принципу, что `LicenseService.now`.
    init(api: any OpenRouterAPI, fileURL: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.api = api
        self.fileURL = fileURL
        self.now = now
    }

    /// Путь по умолчанию:
    /// `~/Library/Application Support/<bundle id>/openrouter-models.json` — тот же приём, что
    /// `TranscriptHistory.init`.
    static func defaultFileURL(fileManager: FileManager = .default) throws -> URL {
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            throw ModelCatalogCacheError.baseDirectoryUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        return appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("openrouter-models.json", isDirectory: false)
    }

    /// Отдаёт каталог моделей. Свежий снимок с диска возвращается без сети; протухший или
    /// отсутствующий снимок идёт в сеть и (при успехе) сохраняется на диск заново; сбой сети —
    /// возвращает снимок любой давности, если он есть, иначе пустой список. Никогда не бросает.
    func load(apiKey: String?) async -> [OpenRouterModel] {
        let currentTime = now()
        let cached = await snapshotFromMemoryOrDisk()

        if let cached, ModelCatalogCacheLogic.isFresh(savedAt: cached.savedAt, now: currentTime) {
            return cached.models
        }

        guard let models = try? await api.models(apiKey: apiKey) else {
            return cached?.models ?? []
        }

        let snapshot = ModelCatalogCacheLogic.Snapshot(savedAt: currentTime, models: models)
        memoize(snapshot)
        await Task.detached(priority: .utility) { [self] in writeSnapshot(snapshot) }.value
        return models
    }

    /// `supportedParameters` модели из снимка на диске — **без сети**, любой давности, не только
    /// свежего (REV-3, R15): `OpenRouterTranslator` зовёт это перед каждой попыткой перевода,
    /// а поход в сеть перед диктовкой запрещён тем же доводом, что и в doc-комментарии класса
    /// (каталог — удобство пикера, не зависимость перевода). `nil` — снимка на диске нет, модели
    /// в нём нет, либо у найденной модели `supportedParameters` не пришёл с провода; во всех трёх
    /// случаях вызывающая сторона (`OpenRouterTranslator.temperature(forSupportedParameters:)`)
    /// трактует `nil` как «неизвестно» и шлёт `temperature` как прежде.
    func cachedSupportedParameters(forModel id: String) async -> [String]? {
        await snapshotFromMemoryOrDisk()?.models.first { $0.id == id }?.supportedParameters
    }

    /// Снимок из памяти, а при первом обращении — с диска, разобранный вне актора вызывающего.
    /// Память заполняется один раз за жизнь процесса и обновляется только сетевым `load`:
    /// файл пишет только этот экземпляр, так что снимок в памяти не может отстать от диска.
    private func snapshotFromMemoryOrDisk() async -> ModelCatalogCacheLogic.Snapshot? {
        if let memoized = memoized() {
            return memoized
        }
        let snapshot = await Task.detached(priority: .userInitiated) { [self] in readSnapshot() }.value
        if let snapshot {
            memoize(snapshot)
        }
        return snapshot
    }

    private func memoized() -> ModelCatalogCacheLogic.Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return memoizedSnapshot
    }

    private func memoize(_ snapshot: ModelCatalogCacheLogic.Snapshot) {
        lock.lock()
        memoizedSnapshot = snapshot
        lock.unlock()
    }

    /// `nil`, если файла нет, его не удалось прочитать или его содержимое не разбирается как
    /// `Snapshot` (повреждённый кэш) — во всех трёх случаях `load` ведёт себя как при пустом
    /// диске: идёт в сеть, а не роняет вызов.
    private func readSnapshot() -> ModelCatalogCacheLogic.Snapshot? {
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(ModelCatalogCacheLogic.Snapshot.self, from: data)
    }

    /// Best-effort запись: сбой (диск полон, каталог недоступен) не должен ронять `load` —
    /// вызывающий код уже получил свежий список моделей, отсутствие кэша на диске лишь означает
    /// повторный сетевой запрос при следующем вызове. Атомарная запись — по образцу
    /// `TranscriptionQueueStore.save`: аварийное завершение процесса посреди записи оставляет
    /// либо старое, либо новое содержимое файла целиком, никогда не половину JSON.
    private func writeSnapshot(_ snapshot: ModelCatalogCacheLogic.Snapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else {
            return
        }

        let fileManager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try? data.write(to: fileURL, options: .atomic)
    }
}
