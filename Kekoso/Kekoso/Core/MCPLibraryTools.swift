//
//  MCPLibraryTools.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Обработчик четырёх инструментов чтения библиотеки (R10, R12): `vocabulary_list`,
/// `vocabulary_add`, `models_list`, `model_install`. Разрушающие `vocabulary_remove` и
/// `model_remove` — не здесь: они требуют подтверждения человеком (`requiresUserInteraction`,
/// см. `MCPToolCatalogue`) и остаются отдельному обработчику `MCPDestructiveTools`, чтобы два
/// обработчика соседней волны не делили один файл.
///
/// Своя реализация `MCPToolHandling`, а не расширение `MCPToolService`: диспетчер (см. её
/// doc-комментарий) не должен знать имена инструментов и растить свитч при каждом новом —
/// добавление обработчика правит только новый файл и список внедрённых зависимостей.
@MainActor
struct MCPLibraryTools: MCPToolHandling {
    /// Четыре имени инструмента, за которые отвечает этот обработчик — `Set`, а не отдельные
    /// `if`, потому что `canHandle` и `run` обязаны соглашаться друг с другом: разошедшийся
    /// список означал бы либо тихий отказ на инструменте, который `run` на самом деле умеет
    /// выполнить, либо наоборот — `run`, вызванный диспетчером на инструменте, которого он
    /// не ждёт.
    private static let handledTools: Set<String> = [
        "vocabulary_list", "vocabulary_add", "models_list", "model_install"
    ]

    private let vocabulary: VocabularyEditing
    private let modelStore: ModelStore
    private let knownModels: [ModelDescriptor]
    private let vocabularyChangeNotice: (any MCPVocabularyChangeNotifying)?

    /// `knownModels` — параметр со значением по умолчанию `ModelCatalogue.all`, а не жёсткая
    /// ссылка на каталог внутри тела методов: тесты подставляют игрушечные дескрипторы, не
    /// собирая реальные пять записей продуктового каталога.
    ///
    /// `vocabularyChangeNotice` — со значением по умолчанию `nil` (REV-8): без него `vocabulary_add`
    /// продолжает менять словарь молча, той же деградацией, какой без разрешения молчит
    /// `RecordingNoticeNotifier`. `AppEnvironment.assembleMCP()` обязана передать сюда реальный
    /// уведомитель (`recordingNotices`, он же реализует этот протокол — см. doc-комментарий
    /// `MCPVocabularyChangeNotifying`), иначе агент сможет тихо переписать словарь диктовки.
    init(
        vocabulary: VocabularyEditing,
        modelStore: ModelStore,
        knownModels: [ModelDescriptor] = ModelCatalogue.all,
        vocabularyChangeNotice: (any MCPVocabularyChangeNotifying)? = nil
    ) {
        self.vocabulary = vocabulary
        self.modelStore = modelStore
        self.knownModels = knownModels
        self.vocabularyChangeNotice = vocabularyChangeNotice
    }

    func canHandle(tool: String) -> Bool {
        Self.handledTools.contains(tool)
    }

    func run(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        switch request.tool {
        case "vocabulary_list":
            return runVocabularyList()
        case "vocabulary_add":
            return runVocabularyAdd(request)
        case "models_list":
            return runModelsList()
        case "model_install":
            return await runModelInstall(request, progress: progress)
        default:
            // Недостижимо, пока `canHandle` и `handledTools` согласованы (см. их doc-комментарий):
            // `MCPToolService` зовёт `run` только на инструменте, на который уже отозвался
            // `canHandle`. Честное сообщение вместо `fatalError` — на случай, если это когда-нибудь
            // разойдётся, отказ не должен ронять процесс приложения.
            return .failed(MCPToolError("MCPLibraryTools cannot handle tool \"\(request.tool)\"."))
        }
    }

    // MARK: - vocabulary_list

    private func runVocabularyList() -> MCPToolOutcome {
        do {
            let entries = try vocabulary.list()
            return .text(vocabularyListText(entries), structured: vocabularyListStructured(entries))
        } catch {
            return .failed(MCPToolError(vocabularyErrorMessage(error)))
        }
    }

    private func vocabularyListText(_ entries: [VocabularyEntry]) -> String {
        guard !entries.isEmpty else { return "The vocabulary is empty — no rules are defined yet." }
        return entries.map { entry in
            entry.replacement.isEmpty
                ? "- \(entry.word) (term: spelling/casing only, no substitution)"
                : "- \(entry.word) → \(entry.replacement)"
        }.joined(separator: "\n")
    }

    private func vocabularyListStructured(_ entries: [VocabularyEntry]) -> MCPValue {
        .object(["entries": .array(entries.map {
            .object(["word": .string($0.word), "replacement": .string($0.replacement)])
        })])
    }

    // MARK: - vocabulary_add

    /// Пачка — обычный случай, а не особый: одно правило приходит списком из одного.
    ///
    /// Правила применяются независимо, и неудача одного не отменяет остальные: агент, заводящий
    /// словарь терминов, обычно шлёт десяток правил разом, и «всё или ничего» заставило бы его
    /// искать виноватое правило перебором. Итог каждого правила уходит в `structuredContent`
    /// отдельной строкой — по ней агент видит, что именно не прошло.
    private func runVocabularyAdd(_ request: MCPWireRequest) -> MCPToolOutcome {
        guard let rawRules = request.arguments["rules"]?.array else {
            return .failed(MCPToolError("vocabulary_add requires a \"rules\" array."))
        }
        guard !rawRules.isEmpty else {
            return .failed(MCPToolError("\"rules\" must contain at least one rule."))
        }

        var results: [MCPValue] = []
        var applied: [MCPVocabularyChangeNoticeLogic.AppliedRule] = []

        for rawRule in rawRules {
            guard let word = rawRule["word"]?.string, let replacement = rawRule["replacement"]?.string else {
                return .failed(MCPToolError(
                    "Every rule needs \"word\" and \"replacement\" string fields " +
                    "(replacement may be an empty string for a term)."
                ))
            }

            do {
                // `VocabularyEditor.add` — не `VocabularyStore` напрямую: слияние (R2, AC13) и
                // сигнал живой диктовке (AC10) уже реализованы там ровно один раз для UI, и второй
                // вызывающий обязан пройти тот же путь, а не собрать его заново (см. doc-комментарий
                // `VocabularyEditing`).
                let outcome = try vocabulary.add(word: word, replacement: replacement)

                // `VocabularyEditor.add` не пишет на диск и не зовёт сигнал, когда искомое пусто
                // по существу (одни пробелы после нормализации) — такое правило обязано дойти до
                // агента как пропущенное, а не как молчаливый успех над правилом, которого нет.
                guard outcome.skipped.isEmpty else {
                    results.append(Self.ruleResult(word: word, replacement: replacement, outcome: "skipped"))
                    continue
                }

                applied.append(.init(word: word, replacement: replacement, outcome: outcome))
                results.append(Self.ruleResult(
                    word: word, replacement: replacement, outcome: Self.outcomeName(outcome)
                ))
            } catch {
                return .failed(MCPToolError(vocabularyErrorMessage(error)))
            }
        }

        // Одно уведомление на всю пачку, а не по одному на правило: десять всплывающих
        // уведомлений подряд человек читает как поломку, а не как новость (тот же принцип
        // «одно сводное на пакет», что у уведомлений о завершении распознавания).
        if let notice = MCPVocabularyChangeNoticeLogic.text(for: applied) {
            vocabularyChangeNotice?.deliver(notice)
        }

        return .text(
            Self.vocabularyAddText(results: results),
            structured: .object(["results": .array(results)])
        )
    }

    private static func ruleResult(word: String, replacement: String, outcome: String) -> MCPValue {
        .object(["word": .string(word), "replacement": .string(replacement), "outcome": .string(outcome)])
    }

    private static func outcomeName(_ outcome: VocabularyMergeOutcome) -> String {
        if outcome.added > 0 { return "added" }
        if outcome.updated > 0 { return "updated" }
        return "unchanged"
    }

    /// Сводка по пачке для агента: сколько добавлено, обновлено, оставлено как есть и пропущено.
    /// Перечислять правила поимённо здесь незачем — они целиком лежат в `structuredContent`,
    /// а текст читает модель, которой достаточно итога.
    private static func vocabularyAddText(results: [MCPValue]) -> String {
        let outcomes = results.compactMap { $0["outcome"]?.string }
        let counts = ["added", "updated", "unchanged", "skipped"].compactMap { name -> String? in
            let count = outcomes.count { $0 == name }
            return count > 0 ? "\(count) \(name)" : nil
        }
        let summary = counts.isEmpty ? "no rules processed" : counts.joined(separator: ", ")
        return "Vocabulary updated: \(summary)."
    }

    private func vocabularyErrorMessage(_ error: Error) -> String {
        guard let storeError = error as? VocabularyStoreError else {
            return "Reading or writing the vocabulary failed: \(error)"
        }
        switch storeError {
        case .baseDirectoryUnavailable:
            return "Kekoso could not access its vocabulary storage on disk."
        case .fileCorrupted:
            return "The vocabulary file on disk is corrupted and could not be read."
        }
    }

    // MARK: - models_list

    private func runModelsList() -> MCPToolOutcome {
        let installedIdentifiers = Set(modelStore.installedModels().map(\.identifier))
        let text = knownModels.isEmpty
            ? "The model catalogue is empty."
            : knownModels.map { model in
                "- \(model.displayName) (\(model.identifier)): " +
                    (installedIdentifiers.contains(model.identifier) ? "installed" : "not installed")
            }.joined(separator: "\n")

        let structured: MCPValue = .object(["models": .array(knownModels.map { model in
            .object([
                "identifier": .string(model.identifier),
                "displayName": .string(model.displayName),
                "installed": .bool(installedIdentifiers.contains(model.identifier))
            ])
        })])

        return .text(text, structured: structured)
    }

    // MARK: - model_install

    /// **Отмена (REV-7).** `AsrModels.download`/`ModelHub.download` (FluidAudio) уже уважают
    /// отмену `Task` сами, до самых байтов: `FileDownloader.streamDownload` внутри пакета
    /// оборачивает каждый файловый `URLSessionDataTask` в `withTaskCancellationHandler` и рвёт
    /// соединение по `onCancel`, а `RetryPolicy`/`ModelHub.loadModels` намеренно не трактуют
    /// отменённую загрузку как повреждение кеша (см. их doc-комментарии в самом пакете) — вся
    /// цепочка вызовов от этого метода до сокета остаётся ОДНИМ `Task` без единой точки, где
    /// создавался бы несвязанный дочерний `Task`, поэтому `task.cancel()` из моста отмены
    /// (`AppEnvironment+MCP.swift`) долетает досюда сам, безо всякой ретрансляции с нашей
    /// стороны. Единственная дыра — окно ДО первого `await` внутри установщика (создание
    /// каталога, проверка свободного места): `try Task.checkCancellation()` ниже закрывает её,
    /// не открывая сеть и не трогая диск вовсе, если вызов отменили ещё до старта.
    private func runModelInstall(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        guard let identifier = request.arguments["identifier"]?.string else {
            return .failed(MCPToolError("model_install requires an \"identifier\" string argument."))
        }
        guard let model = knownModels.first(where: { $0.identifier == identifier }) else {
            return .failed(MCPToolError(
                "Unknown model identifier \"\(identifier)\". Call models_list to see available identifiers."
            ))
        }

        let requestID = request.requestID
        do {
            try Task.checkCancellation()
            // `allowingNetwork` — самый важный пункт этой задачи. Установщики моделей держат
            // сеть закрытой по умолчанию (`ModelDownloadScope.enableOfflineMode()`, вызванный
            // из `FluidAudioASREngine.init`), и без явно открытого окна `AsrModels.load` на
            // неполной установке молча уходит докачивать веса с HuggingFace мимо этого MCP-вызова
            // — прямое нарушение обещания «всё локально» (см. doc-комментарий `ModelDownloadScope`).
            try await ModelDownloadScope.allowingNetwork {
                try await modelStore.download(model) { downloadProgress in
                    progress(MCPWireProgress(
                        requestID: requestID,
                        fraction: downloadProgress.fractionCompleted,
                        message: Self.progressMessage(for: downloadProgress.phase)
                    ))
                }
            }
        } catch is CancellationError {
            return .failed(MCPToolError("Installing \"\(model.displayName)\" was cancelled."))
        } catch let error as ModelStoreError {
            return .failed(MCPToolError(modelInstallErrorMessage(error, model: model)))
        } catch {
            return .failed(MCPToolError("Installing \"\(model.displayName)\" failed: \(error)"))
        }

        return .text(
            "Installed \"\(model.displayName)\".",
            structured: .object(["installed": .bool(true)])
        )
    }

    private static func progressMessage(for phase: DownloadPhase) -> String {
        switch phase {
        case .listing:
            return "Listing model files…"
        case .downloading(let completed, let total):
            return "Downloading model files (\(completed)/\(total))…"
        case .compiling:
            return "Finalizing model installation…"
        }
    }

    /// Нехватка места на диске — отдельный, конкретный исход (второй по важности пункт задачи),
    /// а не тот же общий текст, что у обрыва связи или блокировки сети: агент, увидевший
    /// конкретные числа, может попросить пользователя освободить место, тогда как общее
    /// «не получилось» этого не подсказывает.
    private func modelInstallErrorMessage(_ error: ModelStoreError, model: ModelDescriptor) -> String {
        switch error {
        case .insufficientDiskSpace(let required, let available):
            return "Not enough free disk space to install \"\(model.displayName)\": needs " +
                "\(Self.formatBytes(required)), only \(Self.formatBytes(available)) available."
        case .interrupted(let reason):
            return "Installing \"\(model.displayName)\" was interrupted: \(reason). Retrying usually resumes it."
        case .networkBlocked(let reason):
            return "Installing \"\(model.displayName)\" failed — the network looks blocked: \(reason)."
        case .cancelled:
            return "Installing \"\(model.displayName)\" was cancelled."
        case .unexpectedStatusCode, .sizeMismatch, .checksumMismatch, .fileMissing, .manifestMissing:
            return "Installing \"\(model.displayName)\" failed: \(error)."
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
