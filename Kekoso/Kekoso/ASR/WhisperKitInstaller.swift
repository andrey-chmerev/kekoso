//
//  WhisperKitInstaller.swift
//  Kekoso
//

import Foundation
import WhisperKit

/// Ошибки, специфичные для установки Whisper — в дополнение к `ModelInstallingError`
/// (чужое семейство маршрутизации, общая для всех установщиков) и `ModelStoreError`
/// (сетевые сбои и структурная проверка присутствия файлов).
nonisolated enum WhisperKitInstallerError: Error, Equatable {
    /// Строка варианта из каталога (`ModelFamily.whisper(variant:)`, например
    /// `"large-v3-v20240930_turbo_632MB"`) не сопоставилась ни с одним кейсом `ModelVariant`
    /// пакета WhisperKit — без него нечем решить, какой репозиторий токенайзера качать.
    /// Тихий пропуск шага оставил бы модель без токенайзера до первой диктовки (Pitfall 4);
    /// явная ошибка установки — единственный безопасный выход.
    case unrecognizedVariant(String)
}

/// Установщик семейства Whisper (`WhisperKit.download`) — обе модели каталога, large-v3-turbo
/// и small, обслуживаются одной реализацией: вариант берётся из `ModelDescriptor.family`,
/// репозиторий — из `ModelDescriptor.repoRemotePath`, как и у соседних установщиков.
///
/// **Токенайзер — отдельный сетевой шаг, а не часть `WhisperKit.download` (Pitfall 4).**
/// `WhisperKit.download(variant:downloadBase:from:...)` тянет только CoreML-файлы модели по
/// glob'у варианта из `argmaxinc/whisperkit-coreml` и токенайзера не касается вовсе. Тот живёт
/// в ДРУГОМ репозитории (`openai/whisper-<вариант>`) и подтягивается лениво, только внутри
/// `ModelUtilities.loadTokenizer(for:tokenizerFolder:)` — то есть на первой диктовке, из сети,
/// если раньше его никто не скачал. Поэтому установка здесь — два последовательных сетевых
/// шага: веса, затем явный вызов `loadTokenizer` с тем же `tokenizerFolder`, что получит
/// движок (Task 12) при первой диктовке. Не найдя токенайзер локально по двум путям (Hub-путь
/// и корень `tokenizerFolder`), `loadTokenizer` молча уходит на HuggingFace — офлайн-флага,
/// аналогичного `ModelHub.offlineMode` (см. `ModelDownloadScope`), у WhisperKit нет. Именно
/// поэтому `verify(_:)` обязан проверять наличие `tokenizer.json` ровно по первому (Hub) пути —
/// обрыв между двумя запросами не должен маскироваться повторной тихой докачкой при следующей
/// диктовке, а обязан оставить модель неустановленной.
///
/// **`ModelDownloadScope.allowingNetwork` здесь не единственная защита R13.** Флаг
/// `ModelHub.offlineMode`, который она снимает, — деталь FluidAudio и на путь WhisperKit не
/// влияет. Оборачивание им сохранено ради единообразия с соседями (сеть открыта только на
/// время явной установки), но фактическая защита «вне установки приложение не уходит в сеть»
/// держится на путях: `verify` и движок читают строго фиксированный локальный путь токенайзера
/// (`tokenizerJSONURL`), а не пытаются докачать недостающее сами.
///
/// **Общая точка правды с движком (Task 12).** Путь к `tokenizer.json` вычисляется только
/// функцией `tokenizerJSONURL(forCatalogueVariant:in:)` — движок обязан звать её же с тем же
/// `tokenizerFolder`, что передаёт в `ModelUtilities.loadTokenizer(tokenizerFolder:)`, а не
/// повторять путь вторым литералом: иначе `verify` и первая диктовка проверяют разные места.
nonisolated struct WhisperKitInstaller: ModelInstalling {
    private let storage: ModelStorage
    /// `nonisolated(unsafe)` — по той же причине, что и у `ModelStorage.fileManager`:
    /// `FileManager` не `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    private nonisolated(unsafe) let fileManager: FileManager

    init(storage: ModelStorage, fileManager: FileManager = .default) {
        self.storage = storage
        self.fileManager = fileManager
    }

    /// Каталог, который получают и веса, и токенайзер — второго хранилища не заводим
    /// (см. doc-комментарий типа выше).
    private var downloadBase: URL { storage.modelsDirectoryURL }

    // MARK: - install

    func install(_ model: ModelDescriptor, progress: @escaping (DownloadProgress) -> Void) async throws {
        let catalogueVariant = try whisperVariant(of: model)
        // Сопоставление проверяем ДО сетевого вызова: несопоставившийся вариант — ошибка
        // установки, а не тихий пропуск шага токенайзера после уже скачанных весов.
        guard let modelVariant = Self.modelVariant(matchingCatalogueVariant: catalogueVariant) else {
            throw WhisperKitInstallerError.unrecognizedVariant(catalogueVariant)
        }

        // Каталог создаём ДО проверки места — см. doc-комментарий `ParakeetInstaller.install`
        // для того же порядка вызовов.
        try storage.createDirectoryIfNeeded()
        try storage.ensureFreeSpace(model.approximateTotalSizeBytes)

        do {
            try await ModelDownloadScope.allowingNetwork {
                _ = try await WhisperKit.download(
                    variant: catalogueVariant,
                    downloadBase: downloadBase,
                    from: model.repoRemotePath,
                    progressCallback: { rawProgress in
                        progress(DownloadProgress(
                            phase: .downloading(
                                completed: Int(rawProgress.completedUnitCount),
                                total: Int(rawProgress.totalUnitCount)
                            ),
                            fractionCompleted: rawProgress.fractionCompleted
                        ))
                    }
                )

                // Веса скачаны — сигнализируем `.compiling`, как и гибридные установщики
                // после докачки последнего байта (см. doc-комментарий `DownloadPhase.compiling`
                // в `ModelStore.swift`). Здесь под этой фазой ещё прячется отдельный сетевой
                // шаг — токенайзер (Pitfall 4, см. doc-комментарий типа), а не только
                // финальная раскладка файлов: без неё прогресс застыл бы на 100% на заметное
                // время, и пользователь решил бы, что приложение зависло.
                progress(DownloadProgress(phase: .compiling, fractionCompleted: 1))

                _ = try await ModelUtilities.loadTokenizer(for: modelVariant, tokenizerFolder: downloadBase)
            }
        } catch {
            throw DownloadErrorClassifier.classify(error)
        }

        // Файловые операции загрузки сбрасывают флаг исключения из Time Machine — выставляем
        // заново (Pitfall 34).
        try storage.reapplyBackupExclusion()

        // Структурная проверка сразу после установки — см. тот же довод у `ParakeetInstaller`.
        try verify(model)
    }

    // MARK: - verify

    /// Структурная проверка: веса на месте (каталог варианта существует и не пуст) и
    /// `tokenizer.json` лежит ровно там, где его первым делом ищет
    /// `ModelUtilities.loadTokenizer` (`tokenizerJSONURL`, см. doc-комментарий типа). Отсутствие
    /// любого из двух делает модель неустановленной — в частности, обрыв ровно между загрузкой
    /// весов и токенайзера, а не только полное отсутствие модели.
    func verify(_ model: ModelDescriptor) throws {
        let catalogueVariant = try whisperVariant(of: model)

        let weights = Self.weightsDirectory(for: model, in: downloadBase)
        guard directoryExistsAndIsNonEmpty(weights) else {
            throw ModelStoreError.fileMissing(path: weights.path)
        }

        // «Непустой каталог» — слишком слабый признак для весов: обрыв посреди загрузки
        // оставляет и половину скомпилированных моделей, и `*.partial`-хвосты, а каталог при
        // этом непуст. `ModelLayoutCheck` задаёт второй вопрос — дописано ли то, что лежит
        // (см. её doc-комментарий); для WhisperKit это тем важнее, что офлайн-флага у него нет
        // вовсе и единственная защита R13 здесь — не дать движку подняться.
        guard ModelLayoutCheck.isIntact(at: weights, fileManager: fileManager) else {
            throw ModelStoreError.fileMissing(path: weights.path)
        }

        guard let tokenizerJSON = Self.tokenizerJSONURL(forCatalogueVariant: catalogueVariant, in: downloadBase) else {
            throw WhisperKitInstallerError.unrecognizedVariant(catalogueVariant)
        }
        guard fileManager.fileExists(atPath: tokenizerJSON.path) else {
            throw ModelStoreError.fileMissing(path: tokenizerJSON.path)
        }

        // Существования файла мало. `ModelUtilities.loadTokenizer` ловит **любую** ошибку
        // локальной загрузки (`ModelUtilities.swift:62-65`) и молча уходит на HuggingFace —
        // офлайн-флага, который это остановил бы, у WhisperKit нет. Значит обрезанный на
        // половине `tokenizer.json` (обрыв связи, полный диск, стороннее вмешательство) выглядел
        // бы установленным, а первая же диктовка ушла бы в сеть в обход обещания «всё локально»
        // (R13). Разбор JSON ловит именно этот случай и не стоит ничего: файл — единицы мегабайт,
        // проверка идёт один раз перед подъёмом движка.
        guard isReadableJSONObject(at: tokenizerJSON) else {
            throw ModelStoreError.fileMissing(path: tokenizerJSON.path)
        }
    }

    /// Читается ли файл как непустой JSON-объект. Битый или недокачанный токенайзер обязан
    /// делать модель **неустановленной**, а не источником тихого сетевого запроса на первой
    /// диктовке.
    private func isReadableJSONObject(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), data.isEmpty == false else { return false }
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return false }
        guard let object = parsed as? [String: Any] else { return false }
        return object.isEmpty == false
    }

    // MARK: - remove

    /// Сносит оба каталога модели: веса и токенайзер. Удаляет только подкаталог, специфичный
    /// для ЭТОЙ модели (вариант весов внутри `argmaxinc/whisperkit-coreml`, репозиторий
    /// токенайзера конкретного размера) — не общий репозиторий, который могут разделять другие
    /// записи каталога.
    func remove(_ model: ModelDescriptor) throws {
        let catalogueVariant = try whisperVariant(of: model)

        let weights = Self.weightsDirectory(for: model, in: downloadBase)
        if fileManager.fileExists(atPath: weights.path) {
            try fileManager.removeItem(at: weights)
        }

        if let tokenizerJSON = Self.tokenizerJSONURL(forCatalogueVariant: catalogueVariant, in: downloadBase) {
            let tokenizerDirectory = tokenizerJSON.deletingLastPathComponent()
            if fileManager.fileExists(atPath: tokenizerDirectory.path) {
                try fileManager.removeItem(at: tokenizerDirectory)
            }
        }
    }

    // MARK: - Пути и сопоставление варианта (общая точка правды с Task 12)

    /// Каталог весов модели на диске: `<downloadBase>/models/<repoRemotePath>/<directoryName>` —
    /// та же раскладка, которую строит `HubApiWrapper.localRepoLocation` внутри
    /// `WhisperKit.download`. Сигнатура намеренно свободна от типов WhisperKit (только
    /// `ModelDescriptor`/`URL`) — это единственная причина, по которой тест может проверить
    /// этот путь напрямую: тестовый таргет не линкует WhisperKit (см. doc-комментарий
    /// `WhisperKitAvailability`).
    static func weightsDirectory(for model: ModelDescriptor, in downloadBase: URL) -> URL {
        HubApiWrapper(downloadBase: downloadBase)
            .localRepoLocation(HubApiWrapper.Repo(id: model.repoRemotePath))
            .appendingPathComponent(model.directoryName)
    }

    /// Путь к `tokenizer.json`, который `ModelUtilities.loadTokenizer` проверяет ПЕРВЫМ (её
    /// внутренний `hubTokenizerFolder`) — общая точка правды с Task 12: движок обязан звать
    /// именно эту функцию с тем же `tokenizerFolder`, что передаёт в
    /// `ModelUtilities.loadTokenizer(tokenizerFolder:)`, а не открывать второй путь собственным
    /// литералом. `nil`, если `catalogueVariant` не сопоставился ни с одним `ModelVariant`
    /// пакета — вызывающий обязан считать это ошибкой установки
    /// (`WhisperKitInstallerError.unrecognizedVariant`), а не тихим пропуском шага.
    ///
    /// Сигнатура принимает и возвращает только `String`/`URL`, не типы WhisperKit — по той же
    /// причине, что и `weightsDirectory(for:in:)`.
    static func tokenizerJSONURL(forCatalogueVariant catalogueVariant: String, in tokenizerFolder: URL) -> URL? {
        guard let modelVariant = modelVariant(matchingCatalogueVariant: catalogueVariant) else {
            return nil
        }
        return HubApiWrapper(downloadBase: tokenizerFolder)
            .localRepoLocation(HubApiWrapper.Repo(id: tokenizerRepoID(for: modelVariant)))
            .appendingPathComponent("tokenizer.json")
    }

    /// Сопоставляет строку варианта из каталога (`ModelFamily.whisper(variant:)`, например
    /// `"large-v3-v20240930_turbo_632MB"`) с кейсом `ModelVariant` пакета WhisperKit — по
    /// НАИБОЛЕЕ ДЛИННОМУ совпавшему префиксу `description`, а не по первому попавшемуся:
    /// `"large-v3-v20240930_turbo_632MB"` начинается и с `"large"`, и с `"large-v3"`, и только
    /// более длинный (более специфичный) префикс даёт верный репозиторий токенайзера.
    /// `tokenizerNameForVariant` пакета делает то же сопоставление, но она `internal` и
    /// недоступна отсюда — приходится сравнивать самим. `nil`, если ни один вариант не подошёл.
    static func modelVariant(matchingCatalogueVariant catalogueVariant: String) -> ModelVariant? {
        ModelVariant.allCases
            .filter { catalogueVariant.hasPrefix($0.description) }
            .max { $0.description.count < $1.description.count }
    }

    /// Repo-идентификатор токенайзера на HuggingFace для данного варианта — та же схема имён,
    /// что и `internal`-функция пакета `tokenizerNameForVariant` (`"openai/whisper-" + description`).
    private static func tokenizerRepoID(for modelVariant: ModelVariant) -> String {
        "openai/whisper-\(modelVariant.description)"
    }

    /// Чужое семейство — ошибка маршрутизации диспетчера, и молчать о ней нельзя: попытка
    /// скачать Parakeet/SenseVoice вызовом `WhisperKit.download` положила бы файлы не туда.
    private func whisperVariant(of model: ModelDescriptor) throws -> String {
        guard case .whisper(let variant) = model.family else {
            throw ModelInstallingError.unsupportedFamily(modelIdentifier: model.identifier)
        }
        return variant
    }

    private func directoryExistsAndIsNonEmpty(_ url: URL) -> Bool {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: url.path) else { return false }
        return !contents.isEmpty
    }
}
