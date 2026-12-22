//
//  MCPLibraryToolsTests.swift
//  KekosoTests
//

import FluidAudio
import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// Тесты обработчика инструментов чтения библиотеки (`MCPLibraryTools`, R10, R12):
/// `vocabulary_list`, `vocabulary_add`, `models_list`, `model_install`.
@MainActor
@Suite("Инструменты чтения библиотеки MCP (MCPLibraryTools)")
struct MCPLibraryToolsTests {
    private let clientInfo = MCPClientInfo(name: "test-agent", version: "1.0")

    private func makeRequest(
        tool: String,
        arguments: MCPValue = .object([:]),
        requestID: String = "req-1"
    ) -> MCPWireRequest {
        MCPWireRequest(clientInfo: clientInfo, tool: tool, arguments: arguments, requestID: requestID)
    }

    private func makeModel(identifier: String) -> ModelDescriptor {
        ModelDescriptor(
            identifier: identifier,
            displayName: "Model \(identifier)",
            directoryName: identifier,
            repoRemotePath: "TestOwner/\(identifier)",
            componentPaths: ["file.bin"],
            approximateTotalSizeBytes: 1024
        )
    }

    // MARK: - vocabulary_list

    @Test("vocabulary_list на пустом словаре возвращает пустой список, а не ошибку")
    func vocabularyListHandlesEmptyDictionary() async throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        vocabulary.entriesToReturn = []
        let tools = MCPLibraryTools(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let outcome = await tools.run(makeRequest(tool: "vocabulary_list"), progress: { _ in })

        guard case .text(_, let structured) = outcome, case .object(let fields)? = structured,
              case .array(let entries)? = fields["entries"] else {
            Issue.record("expected .text outcome with a structured empty entries array")
            return
        }
        #expect(entries.isEmpty)
    }

    @Test("vocabulary_list на словаре из 2000+ записей отдаёт их все, не падая")
    func vocabularyListHandlesLargeDictionary() async throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        vocabulary.entriesToReturn = (0..<2_100).map { VocabularyEntry(word: "word\($0)", replacement: "fix\($0)") }
        let tools = MCPLibraryTools(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let outcome = await tools.run(makeRequest(tool: "vocabulary_list"), progress: { _ in })

        guard case .text(_, let structured) = outcome, case .object(let fields)? = structured,
              case .array(let entries)? = fields["entries"] else {
            Issue.record("expected .text outcome with a structured entries array")
            return
        }
        #expect(entries.count == 2_100)
    }

    @Test("vocabulary_list показывает запись с пустой заменой как термин, а не как ошибку")
    func vocabularyListHandlesTermWithEmptyReplacement() async throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        vocabulary.entriesToReturn = [VocabularyEntry(word: "Kekoso", replacement: "")]
        let tools = MCPLibraryTools(vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore())

        let outcome = await tools.run(makeRequest(tool: "vocabulary_list"), progress: { _ in })

        guard case .text(let text, let structured) = outcome, case .object(let fields)? = structured,
              case .array(let entries)? = fields["entries"], case .object(let entry)? = entries.first else {
            Issue.record("expected a single structured entry")
            return
        }
        #expect(entry["word"]?.string == "Kekoso")
        #expect(entry["replacement"]?.string == "")
        #expect(text.contains("Kekoso"))
    }

    // MARK: - vocabulary_add — применяется к следующей же диктовке

    /// Реальный `VocabularyEditor` поверх подставного хранилища — не фейк самого протокола:
    /// задача требует доказать, что `vocabulary_add` доезжает до диктовки немедленно через
    /// сигнал, который зовёт САМ `VocabularyEditor.add`, и что обработчик не вызывает его же
    /// сигнал повторно. Фейк протокола этого бы не проверил — он просто хранил бы счётчик,
    /// который обработчик мог бы дублировать незаметно для теста.
    @Test("vocabulary_add через реальный VocabularyEditor зовёт сигнал перечитывания ровно один раз")
    func vocabularyAddSignalsDictationExactlyOnce() async throws {
        let store = StubVocabularyStore()
        var reloadCount = 0
        let editor = VocabularyEditor(store: store) { reloadCount += 1 }
        let tools = MCPLibraryTools(vocabulary: editor, modelStore: MCPLibraryToolsFakeModelStore())

        let outcome = await tools.run(
            makeRequest(
                tool: "vocabulary_add",
                arguments: .object(["rules": .array([
                    .object(["word": "OpenAI", "replacement": "ОпенЭйАй"])
                ])])
            ),
            progress: { _ in }
        )

        guard case .text = outcome else {
            Issue.record("expected a successful .text outcome")
            return
        }
        #expect(store.storage.map(\.word) == ["OpenAI"])
        #expect(
            reloadCount == 1,
            "ровно один сигнал — обработчик не должен дублировать то, что уже делает VocabularyEditor"
        )
    }

    // MARK: - vocabulary_add — уведомление о правиле, которое поменял агент (REV-8)

    @Test("vocabulary_add о новом правиле называет его в уведомлении, а не безлико «словарь изменён»")
    func vocabularyAddNotifiesAboutNewRule() async throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        vocabulary.outcomeOverride = VocabularyLogic.MergeOutcome(
            entries: [], added: 1, updated: 0, unchanged: 0, skipped: []
        )
        let notice = SpyVocabularyChangeNotifier()
        let tools = MCPLibraryTools(
            vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore(), vocabularyChangeNotice: notice
        )

        _ = await tools.run(
            makeRequest(
                tool: "vocabulary_add",
                arguments: .object(["rules": .array([
                    .object(["word": "OpenAI", "replacement": "ОпенЭйАй"])
                ])])
            ),
            progress: { _ in }
        )

        #expect(notice.delivered.count == 1)
        let text = try #require(notice.delivered.first)
        #expect(text.contains("added"))
        #expect(text.contains("OpenAI"))
        #expect(text.contains("ОпенЭйАй"))
    }

    @Test("vocabulary_add об обновлении даёт свой текст, отличный от текста добавления")
    func vocabularyAddNotifiesAboutUpdatedRuleWithDistinctText() async throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        vocabulary.outcomeOverride = VocabularyLogic.MergeOutcome(
            entries: [], added: 0, updated: 1, unchanged: 0, skipped: []
        )
        let notice = SpyVocabularyChangeNotifier()
        let tools = MCPLibraryTools(
            vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore(), vocabularyChangeNotice: notice
        )

        _ = await tools.run(
            makeRequest(
                tool: "vocabulary_add",
                arguments: .object(["rules": .array([
                    .object(["word": "OpenAI", "replacement": "ОпенЭйАй"])
                ])])
            ),
            progress: { _ in }
        )

        let text = try #require(notice.delivered.first)
        #expect(text.contains("updated"))
        #expect(!text.contains("added a dictation replacement"))
    }

    @Test("vocabulary_add без реального изменения (unchanged) не даёт уведомления вовсе")
    func vocabularyAddDoesNotNotifyWhenNothingChanged() async throws {
        let vocabulary = MCPLibraryToolsFakeVocabularyEditor()
        vocabulary.outcomeOverride = VocabularyLogic.MergeOutcome(
            entries: [], added: 0, updated: 0, unchanged: 1, skipped: []
        )
        let notice = SpyVocabularyChangeNotifier()
        let tools = MCPLibraryTools(
            vocabulary: vocabulary, modelStore: MCPLibraryToolsFakeModelStore(), vocabularyChangeNotice: notice
        )

        _ = await tools.run(
            makeRequest(
                tool: "vocabulary_add",
                arguments: .object(["rules": .array([
                    .object(["word": "OpenAI", "replacement": "ОпенЭйАй"])
                ])])
            ),
            progress: { _ in }
        )

        #expect(notice.delivered.isEmpty)
    }

    /// Доказывает, что правка человека — тот же `VocabularyEditor`, каким внутри себя пользуется
    /// `VocabularyView`, — не будит уведомитель, даже когда он живой и подключён к
    /// `MCPLibraryTools` над тем же самым редактором: правка идёт в обход обработчика MCP
    /// целиком, а не гасится условием внутри него (Done: «изменение словаря человеком из
    /// интерфейса уведомления НЕ порождает»).
    @Test("правка через VocabularyEditor напрямую (путь человека) уведомитель MCP не трогает")
    func directVocabularyEditorEditDoesNotReachMCPNotifier() async throws {
        let store = StubVocabularyStore()
        let editor = VocabularyEditor(store: store) {}
        let notice = SpyVocabularyChangeNotifier()
        _ = MCPLibraryTools(
            vocabulary: editor, modelStore: MCPLibraryToolsFakeModelStore(), vocabularyChangeNotice: notice
        )

        // Человек правит тот же словарь напрямую через `VocabularyEditor` — путём, которым
        // на самом деле пользуется `VocabularyView`, минуя `MCPLibraryTools.run(_:progress:)`.
        _ = try editor.add(word: "OpenAI", replacement: "ОпенЭйАй")

        #expect(store.storage.map(\.word) == ["OpenAI"])
        #expect(notice.delivered.isEmpty, "уведомление — только про действия агента, не человека")
    }

    // MARK: - models_list

    @Test("models_list помечает installed:true только для моделей, которые вернул installedModels()")
    func modelsListMarksInstalledModels() async throws {
        let installedModel = makeModel(identifier: "installed-model")
        let missingModel = makeModel(identifier: "missing-model")
        let modelStore = MCPLibraryToolsFakeModelStore(installed: [installedModel])
        let tools = MCPLibraryTools(
            vocabulary: MCPLibraryToolsFakeVocabularyEditor(),
            modelStore: modelStore,
            knownModels: [installedModel, missingModel]
        )

        let outcome = await tools.run(makeRequest(tool: "models_list"), progress: { _ in })

        guard case .text(_, let structured) = outcome, case .object(let fields)? = structured,
              case .array(let models)? = fields["models"] else {
            Issue.record("expected a structured models array")
            return
        }
        let installedFlags = Dictionary(uniqueKeysWithValues: models.compactMap { model -> (String, Bool)? in
            guard case .object(let fields) = model, let identifier = fields["identifier"]?.string,
                  let installed = fields["installed"]?.bool else { return nil }
            return (identifier, installed)
        })
        #expect(installedFlags["installed-model"] == true)
        #expect(installedFlags["missing-model"] == false)
    }

    // MARK: - model_install — сеть, прогресс, нехватка места

    // Все четыре теста ниже трогают процессный `ModelHub.offlineMode` через
    // `ModelDownloadScope.resetForTesting()`/`allowingNetwork` — флаг общий с
    // `ModelDownloadScopeTests`, `ASREngineTests` и `ModelStoreTests`, и без сериализации
    // `resetForTesting()` одного теста мог бы обнулить счётчик, пока окно сети держит открытым
    // другой сьют, выполняющийся в этот момент параллельно (см. doc-комментарий
    // `ModelDownloadScopeTestSupport.swift`).

    @Test("model_install качает модель внутри открытого окна ModelDownloadScope.allowingNetwork")
    func modelInstallRunsInsideAllowingNetworkScope() async throws {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.resetForTesting()
            let model = makeModel(identifier: "net-model")
            let modelStore = MCPLibraryToolsFakeModelStore()
            let tools = MCPLibraryTools(
                vocabulary: MCPLibraryToolsFakeVocabularyEditor(), modelStore: modelStore, knownModels: [model]
            )

            #expect(ModelHub.offlineMode == true, "перед вызовом сеть должна быть закрыта по умолчанию")

            let outcome = await tools.run(
                makeRequest(tool: "model_install", arguments: .object(["identifier": "net-model"])),
                progress: { _ in }
            )

            guard case .text = outcome else {
                Issue.record("expected a successful .text outcome")
                return
            }
            #expect(modelStore.offlineModeDuringDownload == false, "download обязан идти с уже открытым окном сети")
            #expect(ModelHub.offlineMode == true, "окно обязано закрыться после завершения установки")
        }
    }

    @Test("model_install шлёт кадры прогресса с requestID вызова")
    func modelInstallSendsProgress() async throws {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.resetForTesting()
            let model = makeModel(identifier: "progress-model")
            let modelStore = MCPLibraryToolsFakeModelStore()
            modelStore.progressFrames = [
                Kekoso.DownloadProgress(phase: .listing, fractionCompleted: 0),
                Kekoso.DownloadProgress(phase: .downloading(completed: 1, total: 2), fractionCompleted: 0.5),
                Kekoso.DownloadProgress(phase: .compiling, fractionCompleted: 1)
            ]
            let tools = MCPLibraryTools(
                vocabulary: MCPLibraryToolsFakeVocabularyEditor(), modelStore: modelStore, knownModels: [model]
            )
            let recorder = ProgressRecorder()

            _ = await tools.run(
                makeRequest(
                    tool: "model_install",
                    arguments: .object(["identifier": "progress-model"]),
                    requestID: "req-progress"
                ),
                progress: { recorder.record($0) }
            )

            #expect(recorder.frames.count == 3)
            #expect(recorder.frames.allSatisfy { $0.requestID == "req-progress" })
            #expect(recorder.frames.map(\.fraction) == [0, 0.5, 1])
        }
    }

    @Test("model_install: нехватка места на диске — отдельный исход, а не общий текст провала")
    func modelInstallReportsInsufficientDiskSpaceDistinctly() async throws {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.resetForTesting()
            let model = makeModel(identifier: "big-model")
            let diskSpaceStore = MCPLibraryToolsFakeModelStore()
            diskSpaceStore.downloadError = ModelStoreError.insufficientDiskSpace(required: 500, available: 100)
            let diskSpaceTools = MCPLibraryTools(
                vocabulary: MCPLibraryToolsFakeVocabularyEditor(), modelStore: diskSpaceStore, knownModels: [model]
            )

            let interruptedStore = MCPLibraryToolsFakeModelStore()
            interruptedStore.downloadError = ModelStoreError.interrupted(reason: "connection lost")
            let interruptedTools = MCPLibraryTools(
                vocabulary: MCPLibraryToolsFakeVocabularyEditor(), modelStore: interruptedStore, knownModels: [model]
            )

            let diskSpaceOutcome = await diskSpaceTools.run(
                makeRequest(tool: "model_install", arguments: .object(["identifier": "big-model"])),
                progress: { _ in }
            )
            let interruptedOutcome = await interruptedTools.run(
                makeRequest(tool: "model_install", arguments: .object(["identifier": "big-model"])),
                progress: { _ in }
            )

            guard
                case .failed(let diskSpaceError) = diskSpaceOutcome,
                case .failed(let interruptedError) = interruptedOutcome
            else {
                Issue.record("expected .failed outcomes for both scenarios")
                return
            }
            #expect(diskSpaceError.message.lowercased().contains("disk space"))
            #expect(!interruptedError.message.lowercased().contains("disk space"))
            #expect(diskSpaceError.message != interruptedError.message)
        }
    }

    // MARK: - model_install — отмена (REV-7)

    @Test("отмена объемлющего Task прекращает ожидание model_install, не дожидаясь конца загрузки")
    func modelInstallCancellationStopsWaiting() async throws {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.resetForTesting()
            let model = makeModel(identifier: "cancellable-model")
            let modelStore = CancellationAwareModelStore()
            let tools = MCPLibraryTools(
                vocabulary: MCPLibraryToolsFakeVocabularyEditor(), modelStore: modelStore, knownModels: [model]
            )

            // Тот же приём, каким мостик отмены реально оборачивает вызов инструмента
            // (`AppEnvironment+MCP.swift`, `makeMCPRequestHandler`): объемлющий `Task`, а не
            // прямой `await` — иначе отменять было бы просто нечего.
            let runTask = Task {
                await tools.run(
                    makeRequest(tool: "model_install", arguments: .object(["identifier": "cancellable-model"])),
                    progress: { _ in }
                )
            }

            await waitUntil { modelStore.downloadStarted }
            runTask.cancel()

            let outcome = await runTask.value
            guard case .failed(let error) = outcome else {
                Issue.record("ожидался failed-исход отменённой загрузки, получено \(outcome)")
                return
            }
            #expect(error.message.localizedCaseInsensitiveContains("cancel"))
        }
    }
}
