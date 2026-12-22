//
//  WhisperKitInstallerTests.swift
//  KekosoTests
//

import Foundation
import Testing

@testable import Kekoso

/// Установщик семейства Whisper — то, что можно проверить без сети и без линковки WhisperKit
/// в тестовом таргете (`KekosoTests` не имеет собственной SPM-зависимости, см. doc-комментарий
/// `WhisperKitAvailability`): маршрутизация по семейству, раскладка путей весов и токенайзера
/// (`weightsDirectory(for:in:)`/`tokenizerJSONURL(forCatalogueVariant:in:)` — обе сигнатуры
/// намеренно свободны от типов WhisperKit), структурная проверка `verify` и идемпотентное
/// удаление. Сам вызов `WhisperKit.download`/`ModelUtilities.loadTokenizer` — на временном
/// каталоге во `NSTemporaryDirectory()`, как у `ParakeetInstallerTests`.
@Suite("Установщик Whisper (WhisperKitInstaller)")
struct WhisperKitInstallerTests {
    // MARK: - Фикстуры

    private func makeTemporaryStorage() -> (storage: ModelStorage, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("WhisperKitInstallerTests-\(UUID().uuidString)", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("Models.noindex", isDirectory: true)
        return (ModelStorage(baseDirectory: modelsDirectory), root)
    }

    private func layOutStubFile(at url: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("stub".utf8).write(to: url)
    }

    /// Веса укладываются так, как выглядит дописанная до конца загрузка: `config.json` плюс
    /// скомпилированные модели, каждая с `coremldata.bin` внутри. Пустого или почти пустого
    /// каталога больше недостаточно — `verify` спрашивает у `ModelLayoutCheck`, дописано ли то,
    /// что лежит (см. её doc-комментарий). Тестам про токенайзер это нужно не меньше, чем тесту
    /// про успех: иначе они падали бы на весах и перестали бы проверять свою причину.
    private func layOutWeights(at directory: URL) throws {
        try layOutStubFile(at: directory.appendingPathComponent("config.json"))
        for model in ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"] {
            try layOutStubFile(
                at: directory.appendingPathComponent(model).appendingPathComponent("coremldata.bin")
            )
        }
    }

    /// Токенайзер укладывается **валидным** JSON: `verify` разбирает его, а не только смотрит
    /// на существование файла — иначе обрезанный на половине токенайзер выглядел бы
    /// установленным (см. тест про недокачанный токенайзер ниже).
    private func layOutTokenizer(at url: URL, contents: String = #"{"model":{"type":"BPE"}}"#) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: url)
    }

    // MARK: - Пути: веса

    /// Ловушка `to:`/`downloadBase:` наоборот, чем у Parakeet и FluidRepo (Pitfall 2, см.
    /// doc-комментарии соседних установщиков): у WhisperKit это раскладка Hub-кеша
    /// `<downloadBase>/models/<repo>/<variantPath>`, а не «каталог, куда положить» напрямую.
    @Test("weightsDirectory строит путь через Hub-раскладку models/<repo>/<directoryName>")
    func weightsDirectoryUsesHubLayout() {
        let downloadBase = URL(fileURLWithPath: "/tmp/base")
        let expected = downloadBase
            .appendingPathComponent("models")
            .appendingPathComponent("argmaxinc/whisperkit-coreml")
            .appendingPathComponent("openai_whisper-small_216MB")

        let actual = WhisperKitInstaller.weightsDirectory(for: .whisperSmall, in: downloadBase)

        #expect(actual == expected)
    }

    @Test("weightsDirectory различает две модели каталога одним и тем же репозиторием")
    func weightsDirectoryDistinguishesVariants() {
        let downloadBase = URL(fileURLWithPath: "/tmp/base")

        let small = WhisperKitInstaller.weightsDirectory(for: .whisperSmall, in: downloadBase)
        let turbo = WhisperKitInstaller.weightsDirectory(for: .whisperLargeV3Turbo, in: downloadBase)

        #expect(small != turbo)
    }

    // MARK: - Пути: токенайзер

    /// `"small_216MB"` начинается с `"small"` — единственного подходящего варианта, репозиторий
    /// токенайзера — `openai/whisper-small`.
    @Test("tokenizerJSONURL сопоставляет small_216MB с openai/whisper-small")
    func tokenizerJSONURLResolvesSmall() {
        let downloadBase = URL(fileURLWithPath: "/tmp/base")
        let expected = downloadBase
            .appendingPathComponent("models")
            .appendingPathComponent("openai/whisper-small")
            .appendingPathComponent("tokenizer.json")

        let actual = WhisperKitInstaller.tokenizerJSONURL(forCatalogueVariant: "small_216MB", in: downloadBase)

        #expect(actual == expected)
    }

    /// Самый важный случай: `"large-v3-v20240930_turbo_632MB"` начинается и с `"large"`, и с
    /// `"large-v3"` — без сопоставления по НАИБОЛЕЕ ДЛИННОМУ префиксу это ушло бы на токенайзер
    /// обычного `large`, а не `large-v3`, и первая диктовка получила бы не тот токенайзер.
    @Test("tokenizerJSONURL сопоставляет турбо-вариант с large-v3, а не с более коротким large")
    func tokenizerJSONURLResolvesLargeV3TurboByLongestPrefix() {
        let downloadBase = URL(fileURLWithPath: "/tmp/base")
        let expected = downloadBase
            .appendingPathComponent("models")
            .appendingPathComponent("openai/whisper-large-v3")
            .appendingPathComponent("tokenizer.json")

        let actual = WhisperKitInstaller.tokenizerJSONURL(
            forCatalogueVariant: "large-v3-v20240930_turbo_632MB", in: downloadBase
        )

        #expect(actual == expected)
    }

    @Test("tokenizerJSONURL возвращает nil для варианта, не сопоставившегося ни с одним ModelVariant")
    func tokenizerJSONURLReturnsNilForUnrecognizedVariant() {
        let downloadBase = URL(fileURLWithPath: "/tmp/base")

        let actual = WhisperKitInstaller.tokenizerJSONURL(forCatalogueVariant: "not-a-real-variant", in: downloadBase)

        #expect(actual == nil)
    }

    // MARK: - verify

    @Test("verify на пустом каталоге сообщает об отсутствующих файлах, а не о пустом успехе")
    func verifyFailsOnEmptyDirectory() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = WhisperKitInstaller(storage: storage)

        #expect(throws: ModelStoreError.self) {
            try installer.verify(.whisperSmall)
        }
    }

    @Test("verify проходит, когда на месте и веса, и tokenizer.json")
    func verifySucceedsWhenBothPresent() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.whisperSmall
        let downloadBase = storage.modelsDirectoryURL

        try layOutWeights(at: WhisperKitInstaller.weightsDirectory(for: model, in: downloadBase))
        let tokenizerJSON = try #require(
            WhisperKitInstaller.tokenizerJSONURL(forCatalogueVariant: "small_216MB", in: downloadBase)
        )
        try layOutTokenizer(at: tokenizerJSON)

        try WhisperKitInstaller(storage: storage).verify(model)
    }

    /// Обрыв ровно между двумя сетевыми шагами (Pitfall 4, см. doc-комментарий типа): веса
    /// докачаны, а токенайзер — ещё нет. Модель обязана остаться неустановленной, а не
    /// казаться готовой до первой диктовки, которая тихо уйдёт в сеть за токенайзером сама.
    @Test("verify не проходит, если веса есть, а tokenizer.json ещё не докачан")
    func verifyFailsWhenTokenizerMissing() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.whisperSmall
        let downloadBase = storage.modelsDirectoryURL

        try layOutWeights(at: WhisperKitInstaller.weightsDirectory(for: model, in: downloadBase))

        #expect(throws: ModelStoreError.self) {
            try WhisperKitInstaller(storage: storage).verify(model)
        }
    }

    /// Обрыв может оставить не отсутствующий файл, а **обрезанный**. Для
    /// `ModelUtilities.loadTokenizer` это неотличимо от отсутствия: она ловит любую ошибку
    /// локального разбора и молча уходит на HuggingFace, а офлайн-флага у WhisperKit нет.
    /// Значит проверки «файл на месте» недостаточно — иначе первая же диктовка нарушила бы
    /// обещание «всё локально» (R13).
    @Test("verify не проходит, если tokenizer.json на месте, но обрезан")
    func verifyFailsOnTruncatedTokenizer() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.whisperSmall
        let downloadBase = storage.modelsDirectoryURL

        try layOutWeights(at: WhisperKitInstaller.weightsDirectory(for: model, in: downloadBase))
        let tokenizerJSON = try #require(
            WhisperKitInstaller.tokenizerJSONURL(forCatalogueVariant: "small_216MB", in: downloadBase)
        )
        // Ровно то, что оставляет обрыв связи посреди записи файла.
        try layOutTokenizer(at: tokenizerJSON, contents: #"{"model":{"type":"BP"#)

        #expect(throws: ModelStoreError.self) {
            try WhisperKitInstaller(storage: storage).verify(model)
        }
    }

    @Test("verify не проходит на пустом tokenizer.json")
    func verifyFailsOnEmptyTokenizer() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.whisperSmall
        let downloadBase = storage.modelsDirectoryURL

        try layOutWeights(at: WhisperKitInstaller.weightsDirectory(for: model, in: downloadBase))
        let tokenizerJSON = try #require(
            WhisperKitInstaller.tokenizerJSONURL(forCatalogueVariant: "small_216MB", in: downloadBase)
        )
        try layOutTokenizer(at: tokenizerJSON, contents: "")

        #expect(throws: ModelStoreError.self) {
            try WhisperKitInstaller(storage: storage).verify(model)
        }
    }

    @Test("verify не проходит, если токенайзер есть, а веса ещё не докачаны")
    func verifyFailsWhenWeightsMissing() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.whisperSmall
        let downloadBase = storage.modelsDirectoryURL

        let tokenizerJSON = try #require(
            WhisperKitInstaller.tokenizerJSONURL(forCatalogueVariant: "small_216MB", in: downloadBase)
        )
        try layOutTokenizer(at: tokenizerJSON)

        #expect(throws: ModelStoreError.self) {
            try WhisperKitInstaller(storage: storage).verify(model)
        }
    }

    // MARK: - remove

    @Test("remove на отсутствующих каталогах не бросает — повторное удаление безопасно")
    func removeIsIdempotent() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        try WhisperKitInstaller(storage: storage).remove(.whisperSmall)
    }

    @Test("remove сносит оба каталога — веса и токенайзер")
    func removeDeletesBothDirectories() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor.whisperSmall
        let downloadBase = storage.modelsDirectoryURL
        let weights = WhisperKitInstaller.weightsDirectory(for: model, in: downloadBase)
        let tokenizerJSON = try #require(
            WhisperKitInstaller.tokenizerJSONURL(forCatalogueVariant: "small_216MB", in: downloadBase)
        )
        try layOutWeights(at: weights)
        try layOutTokenizer(at: tokenizerJSON)

        try WhisperKitInstaller(storage: storage).remove(model)

        #expect(FileManager.default.fileExists(atPath: weights.path) == false)
        #expect(FileManager.default.fileExists(atPath: tokenizerJSON.deletingLastPathComponent().path) == false)
    }

    // MARK: - чужое семейство

    /// Диспетчер (`CompositeModelStore`) обязан маршрутизировать по семейству, но установщик
    /// не полагается на его добросовестность: чужая модель — внятная ошибка, а не попытка
    /// скачать Parakeet/SenseVoice вызовом `WhisperKit.download`.
    @Test("install чужого семейства отвергается с внятной ошибкой, а не молча качается")
    func installRejectsForeignFamily() async throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        await #expect(throws: ModelInstallingError.unsupportedFamily(
            modelIdentifier: ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier
        )) {
            try await WhisperKitInstaller(storage: storage).install(.parakeetTDTv3Int8Catalogued) { _ in }
        }
    }

    @Test("verify чужого семейства тоже отвергается")
    func verifyRejectsForeignFamily() throws {
        let (storage, root) = makeTemporaryStorage()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: ModelInstallingError.self) {
            try WhisperKitInstaller(storage: storage).verify(.senseVoiceSmallInt8)
        }
    }
}
