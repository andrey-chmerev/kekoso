//
//  OpenRouterModelCatalogStoreTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Фейк `OpenRouterAPI` в памяти — тесты каталога не должны ходить в сеть. Реализует протокол
/// целиком (три ручки), хотя тесту нужна только `models(apiKey:)` — `keyInfo`/`chatCompletion`
/// заведомо не вызываются `OpenRouterModelCatalogStore` и бросают распознаваемую ошибку, если
/// это когда-нибудь перестанет быть так. `NSLock` — по образцу `FakeOpenRouterHTTPTransport`
/// (`OpenRouterAPITests.swift`): критическая секция синхронна и не пересекает `await` в `models`.
private nonisolated final class FakeOpenRouterModelCatalogAPI: OpenRouterAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var storedModelsResult: Result<[OpenRouterModel], Error> = .success([])
    private var storedCallCount = 0

    var modelsResult: Result<[OpenRouterModel], Error> {
        get { lock.lock(); defer { lock.unlock() }; return storedModelsResult }
        set { lock.lock(); defer { lock.unlock() }; storedModelsResult = newValue }
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCallCount
    }

    func keyInfo(apiKey: String) async throws -> OpenRouterKeyInfo {
        throw FakeOpenRouterModelCatalogAPIError.notImplemented
    }

    func models(apiKey: String?) async throws -> [OpenRouterModel] {
        try recordCall().get()
    }

    func chatCompletion(_ body: OpenRouterChatRequest, apiKey: String) async throws -> OpenRouterChatResponse {
        throw FakeOpenRouterModelCatalogAPIError.notImplemented
    }

    /// Синхронная критическая секция целиком: фиксирует вызов и снимает сконфигурированный
    /// исход одним захватом блокировки, до `try`/`await` в `models`, а не по частям вокруг него.
    private func recordCall() -> Result<[OpenRouterModel], Error> {
        lock.lock()
        defer { lock.unlock() }
        storedCallCount += 1
        return storedModelsResult
    }
}

private enum FakeOpenRouterModelCatalogAPIError: Error {
    case notImplemented
}

@Suite("Каталог моделей OpenRouter с кэшем (OpenRouterModelCatalogStore)")
struct OpenRouterModelCatalogStoreTests {
    private func makeTempFileURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    }

    private func makeModel(id: String) -> OpenRouterModel {
        OpenRouterModel(id: id, name: id, pricing: nil, supportedParameters: nil)
    }

    private func writeSnapshot(_ snapshot: ModelCatalogCacheLogic.Snapshot, to fileURL: URL) throws {
        try JSONEncoder().encode(snapshot).write(to: fileURL)
    }

    private func readSnapshot(at fileURL: URL) throws -> ModelCatalogCacheLogic.Snapshot {
        try JSONDecoder().decode(ModelCatalogCacheLogic.Snapshot.self, from: Data(contentsOf: fileURL))
    }

    @Test("Пустой диск: сеть вызывается, снимок записан")
    func emptyDiskFetchesAndWritesSnapshot() async throws {
        let fileURL = makeTempFileURL()
        let api = FakeOpenRouterModelCatalogAPI()
        let models = [makeModel(id: "openrouter/free")]
        api.modelsResult = .success(models)
        let now = Date(timeIntervalSince1970: 1_000_000)
        let store = OpenRouterModelCatalogStore(api: api, fileURL: fileURL, now: { now })

        let result = await store.load(apiKey: nil)

        #expect(result == models)
        #expect(api.callCount == 1)
        let snapshot = try readSnapshot(at: fileURL)
        #expect(snapshot.models == models)
        #expect(snapshot.savedAt == now)
    }

    @Test("Снимок 10 минут давности: сеть не вызывается, отдан снимок")
    func freshSnapshotSkipsNetwork() async throws {
        let fileURL = makeTempFileURL()
        let baseTime = Date(timeIntervalSince1970: 1_000_000)
        let cachedModels = [makeModel(id: "cached/model")]
        try writeSnapshot(ModelCatalogCacheLogic.Snapshot(savedAt: baseTime, models: cachedModels), to: fileURL)
        let api = FakeOpenRouterModelCatalogAPI()
        api.modelsResult = .success([makeModel(id: "network/model")])
        let store = OpenRouterModelCatalogStore(
            api: api,
            fileURL: fileURL,
            now: { baseTime.addingTimeInterval(600) }
        )

        let result = await store.load(apiKey: nil)

        #expect(result == cachedModels)
        #expect(api.callCount == 0)
    }

    @Test("Снимок 2 часа давности и сеть жива: возвращён новый список, снимок на диске обновлён")
    func staleSnapshotRefreshesFromNetwork() async throws {
        let fileURL = makeTempFileURL()
        let baseTime = Date(timeIntervalSince1970: 1_000_000)
        let oldModels = [makeModel(id: "old/model")]
        try writeSnapshot(ModelCatalogCacheLogic.Snapshot(savedAt: baseTime, models: oldModels), to: fileURL)
        let newModels = [makeModel(id: "new/model")]
        let api = FakeOpenRouterModelCatalogAPI()
        api.modelsResult = .success(newModels)
        let now = baseTime.addingTimeInterval(7200)
        let store = OpenRouterModelCatalogStore(api: api, fileURL: fileURL, now: { now })

        let result = await store.load(apiKey: nil)

        #expect(result == newModels)
        #expect(api.callCount == 1)
        let snapshot = try readSnapshot(at: fileURL)
        #expect(snapshot.models == newModels)
        #expect(snapshot.savedAt == now)
    }

    @Test("AC11: снимок 2 часа давности и сеть упала — отдан старый снимок")
    func staleSnapshotFallsBackToDiskWhenNetworkFails() async throws {
        let fileURL = makeTempFileURL()
        let baseTime = Date(timeIntervalSince1970: 1_000_000)
        let oldModels = [makeModel(id: "old/model")]
        try writeSnapshot(ModelCatalogCacheLogic.Snapshot(savedAt: baseTime, models: oldModels), to: fileURL)
        let api = FakeOpenRouterModelCatalogAPI()
        api.modelsResult = .failure(URLError(.notConnectedToInternet))
        let store = OpenRouterModelCatalogStore(
            api: api,
            fileURL: fileURL,
            now: { baseTime.addingTimeInterval(7200) }
        )

        let result = await store.load(apiKey: nil)

        #expect(result == oldModels)
        #expect(api.callCount == 1)
    }

    @Test("Ни снимка на диске, ни сети: возвращён пустой список")
    func noSnapshotNoNetworkReturnsEmpty() async throws {
        let fileURL = makeTempFileURL()
        let api = FakeOpenRouterModelCatalogAPI()
        api.modelsResult = .failure(URLError(.notConnectedToInternet))
        let store = OpenRouterModelCatalogStore(api: api, fileURL: fileURL, now: Date.init)

        let result = await store.load(apiKey: nil)

        #expect(result.isEmpty)
        #expect(api.callCount == 1)
    }

    @Test("Повреждённый файл кэша: сеть вызывается, файл перезаписан валидным снимком")
    func corruptedCacheFileTriggersNetworkAndOverwrite() async throws {
        let fileURL = makeTempFileURL()
        try Data("это не json".utf8).write(to: fileURL)
        let models = [makeModel(id: "openrouter/free")]
        let api = FakeOpenRouterModelCatalogAPI()
        api.modelsResult = .success(models)
        let now = Date(timeIntervalSince1970: 2_000_000)
        let store = OpenRouterModelCatalogStore(api: api, fileURL: fileURL, now: { now })

        let result = await store.load(apiKey: nil)

        #expect(result == models)
        #expect(api.callCount == 1)
        let snapshot = try readSnapshot(at: fileURL)
        #expect(snapshot.models == models)
        #expect(snapshot.savedAt == now)
    }

    // MARK: - REV-3, R15: cachedSupportedParameters — чтение снимка без сети

    @Test("cachedSupportedParameters: модель есть в снимке — отдан её список без сети")
    func cachedSupportedParametersReadsFromSnapshotWithoutNetwork() async throws {
        let fileURL = makeTempFileURL()
        let model = OpenRouterModel(
            id: "vendor/x", name: "X", pricing: nil, supportedParameters: ["max_completion_tokens"]
        )
        try writeSnapshot(
            ModelCatalogCacheLogic.Snapshot(savedAt: Date(timeIntervalSince1970: 1_000_000), models: [model]),
            to: fileURL
        )
        let api = FakeOpenRouterModelCatalogAPI()
        let store = OpenRouterModelCatalogStore(api: api, fileURL: fileURL, now: Date.init)

        let params = await store.cachedSupportedParameters(forModel: "vendor/x")

        #expect(params == ["max_completion_tokens"])
        #expect(api.callCount == 0)
    }

    @Test("cachedSupportedParameters: снимок читается с диска один раз, дальше — из памяти (REV-17)")
    func cachedSupportedParametersIsMemoizedAfterFirstRead() async throws {
        let fileURL = makeTempFileURL()
        let model = OpenRouterModel(id: "vendor/x", name: "X", pricing: nil, supportedParameters: ["temperature"])
        try writeSnapshot(
            ModelCatalogCacheLogic.Snapshot(savedAt: Date(timeIntervalSince1970: 1_000_000), models: [model]),
            to: fileURL
        )
        let store = OpenRouterModelCatalogStore(api: FakeOpenRouterModelCatalogAPI(), fileURL: fileURL, now: Date.init)

        _ = await store.cachedSupportedParameters(forModel: "vendor/x")
        // Файл исчез между вызовами — второй ответ обязан прийти из памяти, а не стать nil.
        try FileManager.default.removeItem(at: fileURL)

        #expect(await store.cachedSupportedParameters(forModel: "vendor/x") == ["temperature"])
    }

    @Test("cachedSupportedParameters: снимок любой давности годится, не только свежий")
    func cachedSupportedParametersReadsStaleSnapshot() async throws {
        let fileURL = makeTempFileURL()
        let model = OpenRouterModel(id: "vendor/x", name: "X", pricing: nil, supportedParameters: ["temperature"])
        try writeSnapshot(
            ModelCatalogCacheLogic.Snapshot(savedAt: Date(timeIntervalSince1970: 0), models: [model]),
            to: fileURL
        )
        let api = FakeOpenRouterModelCatalogAPI()
        let farFuture = Date(timeIntervalSince1970: 999_999_999)
        let store = OpenRouterModelCatalogStore(api: api, fileURL: fileURL, now: { farFuture })

        let params = await store.cachedSupportedParameters(forModel: "vendor/x")

        #expect(params == ["temperature"])
        #expect(api.callCount == 0)
    }

    @Test("cachedSupportedParameters: без снимка на диске — nil, без сети")
    func cachedSupportedParametersReturnsNilWithoutSnapshot() async {
        let fileURL = makeTempFileURL()
        let api = FakeOpenRouterModelCatalogAPI()
        let store = OpenRouterModelCatalogStore(api: api, fileURL: fileURL, now: Date.init)

        #expect(await store.cachedSupportedParameters(forModel: "vendor/x") == nil)
        #expect(api.callCount == 0)
    }

    @Test("cachedSupportedParameters: модель есть в снимке, но не в запрошенном id — nil")
    func cachedSupportedParametersReturnsNilForUnknownModel() async throws {
        let fileURL = makeTempFileURL()
        let model = OpenRouterModel(id: "vendor/x", name: "X", pricing: nil, supportedParameters: ["temperature"])
        try writeSnapshot(
            ModelCatalogCacheLogic.Snapshot(savedAt: Date(timeIntervalSince1970: 1_000_000), models: [model]),
            to: fileURL
        )
        let api = FakeOpenRouterModelCatalogAPI()
        let store = OpenRouterModelCatalogStore(api: api, fileURL: fileURL, now: Date.init)

        #expect(await store.cachedSupportedParameters(forModel: "vendor/y") == nil)
    }
}
