//
//  MCPHistoryTools.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Чтение истории диктовки — за протоколом, тем же приёмом, что `TranscriptStoring` рядом с
/// `DictationCoordinator`: обработчик обязан тестироваться без файловой системы.
///
/// Отдельный протокол от `TranscriptStoring`, а не метод, дописанный в него: тот описывает
/// **запись** истории конвейером диктовки, и запись — операция, которой у чтения быть не
/// должно вовсе. Обработчик, физически не умеющий писать, не сможет испортить историю
/// пользователя даже по ошибке в правке (тот же довод, по которому `MCPDestructiveTools`
/// не держит ссылки на `VocabularyEditing`).
protocol TranscriptHistoryReading: Sendable {
    func readAll() throws -> [TranscriptRecord]
}

extension TranscriptHistory: TranscriptHistoryReading {}

/// Обработчик четырёх инструментов чтения истории: `history_list`, `transcripts_list`,
/// `recordings_list`, `recording_get`.
///
/// **Что этот тип отдаёт наружу.** Всё, что человек когда-либо диктовал, расшифровывал и
/// записывал на созвонах, — то есть самые личные данные, какие есть в приложении. Поэтому у
/// него, единственного во всём каталоге, свой гейт: `isAccessEnabled` (в живой сборке —
/// `AppPreferences.mcpHistoryAccess`, выключенный по умолчанию). Гейт стоит **на исполнении**,
/// а не на выдаче каталога: инструменты видны агенту всегда, и попытка вызвать их при
/// выключенном тумблере обязана упереться в честный отказ, а не молча пропасть из списка (см.
/// doc-комментарий `MCPToolService` про CVE-2026-46519 — фильтр на `tools/list` не защищает
/// ничего).
///
/// **Почему гейт здесь, а не в диспетчере.** `MCPToolService` не знает имён инструментов
/// принципиально (см. её doc-комментарий), и проверка «этот инструмент читает историю»
/// потребовала бы завести там список имён — то самое разветвление, ради отсутствия которого
/// заведён `MCPToolHandling`. Здесь же гейт стоит первым в `run` — до разбора аргументов и до
/// единственного обращения к диску, — то есть выключенный тумблер означает, что файл истории
/// не открывался вовсе.
///
/// Три хранилища приходят по отдельности и каждое опционально: без Application Support любое
/// из них может не собраться, и тогда свой инструмент честно отвечает «хранилище недоступно»,
/// а три остальных продолжают работать — то же мягкое отсутствие, что и во всём окружении.
@MainActor
struct MCPHistoryTools: MCPToolHandling {
    /// Причина отказа при выключенном тумблере — называет ровно ту настройку, которую человеку
    /// надо включить, чтобы агент перестал упираться в отказ и не начал искать обход.
    static let accessDisabledReason =
        "Reading Kekoso's dictation history, transcripts and call recordings is turned off. " +
        "The person at this Mac can turn it on in Kekoso → MCP → \"Let agents read your history " +
        "and recordings\". Ask them to do it; there is no other way in."

    /// Четыре имени — `Set` по той же причине, что и у `MCPLibraryTools.handledTools`:
    /// `canHandle` и `run` обязаны соглашаться друг с другом.
    private static let handledTools: Set<String> = [
        "history_list", "transcripts_list", "recordings_list", "recording_get"
    ]

    private let history: (any TranscriptHistoryReading)?
    private let transcripts: (any FileTranscriptStoring)?
    private let recordings: (any RecordingStoring)?
    private let isAccessEnabled: () -> Bool

    /// `isAccessEnabled` — замыканием, а не значением: человек переключает тумблер, пока
    /// приложение работает, и снимок, взятый при сборке обработчика, разрешал бы (или
    /// запрещал) чтение по состоянию настройки на момент запуска. Тот же приём, что у
    /// `activeModelIdentifierProvider` в `ModelsLibraryView`.
    init(
        history: (any TranscriptHistoryReading)?,
        transcripts: (any FileTranscriptStoring)?,
        recordings: (any RecordingStoring)?,
        isAccessEnabled: @escaping () -> Bool
    ) {
        self.history = history
        self.transcripts = transcripts
        self.recordings = recordings
        self.isAccessEnabled = isAccessEnabled
    }

    func canHandle(tool: String) -> Bool {
        Self.handledTools.contains(tool)
    }

    func run(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        // Первым и до всего остального: при выключенном тумблере ни один файл истории не
        // открывается — отказ не должен зависеть от того, удалось ли прочитать диск.
        guard isAccessEnabled() else {
            return .denied(.disabled(Self.accessDisabledReason))
        }

        switch request.tool {
        case "history_list":
            return runHistoryList(request)
        case "transcripts_list":
            return runTranscriptsList(request)
        case "recordings_list":
            return runRecordingsList(request)
        case "recording_get":
            return runRecordingGet(request)
        default:
            // Недостижимо, пока `canHandle` и `handledTools` согласованы (см. их
            // doc-комментарий) — честный отказ вместо `fatalError`, если это разойдётся.
            return .failed(MCPToolError("MCPHistoryTools cannot handle tool \"\(request.tool)\"."))
        }
    }

    // MARK: - history_list

    private func runHistoryList(_ request: MCPWireRequest) -> MCPToolOutcome {
        guard let history else {
            return .failed(MCPToolError("Kekoso could not open its dictation history on this Mac."))
        }
        let scope: Selection
        switch selection(from: request) {
        case .success(let value): scope = value
        case .failure(let error): return .failed(MCPToolError(error.message))
        }

        let records: [TranscriptRecord]
        do {
            records = try history.readAll()
        } catch {
            return .failed(MCPToolError("Reading the dictation history failed: \(error)."))
        }

        let picked = MCPHistoryLogic.select(
            records, date: \.date, window: scope.window, limit: scope.limit
        )
        let payload = MCPHistoryPayload.history(entries: picked.entries, totalCount: picked.totalCount)
        return .text(payload.text, structured: payload.structured)
    }

    // MARK: - transcripts_list

    private func runTranscriptsList(_ request: MCPWireRequest) -> MCPToolOutcome {
        guard let transcripts else {
            return .failed(MCPToolError("Kekoso could not open its file and link transcripts on this Mac."))
        }
        let scope: Selection
        switch selection(from: request) {
        case .success(let value): scope = value
        case .failure(let error): return .failed(MCPToolError(error.message))
        }

        let records: [FileTranscriptRecord]
        do {
            records = try transcripts.readAll()
        } catch {
            return .failed(MCPToolError("Reading the file and link transcripts failed: \(error)."))
        }

        // `id` — тот же инструмент, а не второй (см. каталог): разница между списком и одной
        // записью здесь ровно в объёме текста, а не в действии.
        if let rawID = request.arguments["id"]?.string {
            guard let id = UUID(uuidString: rawID) else {
                return .failed(MCPToolError("\"id\" is not a valid identifier: \"\(rawID)\"."))
            }
            guard let record = records.first(where: { $0.id == id }) else {
                return .failed(MCPToolError(
                    "No transcript with id \(rawID). Call transcripts_list without id to see what is stored."
                ))
            }
            let payload = MCPHistoryPayload.transcript(record)
            return .text(payload.text, structured: payload.structured)
        }

        let picked = MCPHistoryLogic.select(
            records, date: \.date, window: scope.window, limit: scope.limit
        )
        let payload = MCPHistoryPayload.transcripts(entries: picked.entries, totalCount: picked.totalCount)
        return .text(payload.text, structured: payload.structured)
    }

    // MARK: - recordings_list

    private func runRecordingsList(_ request: MCPWireRequest) -> MCPToolOutcome {
        guard let recordings else {
            return .failed(MCPToolError("Kekoso could not open its call recordings on this Mac."))
        }
        let scope: Selection
        switch selection(from: request) {
        case .success(let value): scope = value
        case .failure(let error): return .failed(MCPToolError(error.message))
        }

        let stored: [CallRecording]
        do {
            stored = try recordings.readAll()
        } catch {
            return .failed(MCPToolError("Reading the call recordings failed: \(error)."))
        }

        let picked = MCPHistoryLogic.select(
            stored, date: \.startedAt, window: scope.window, limit: scope.limit
        )
        let payload = MCPHistoryPayload.recordings(entries: picked.entries, totalCount: picked.totalCount)
        return .text(payload.text, structured: payload.structured)
    }

    // MARK: - recording_get

    private func runRecordingGet(_ request: MCPWireRequest) -> MCPToolOutcome {
        guard let recordings else {
            return .failed(MCPToolError("Kekoso could not open its call recordings on this Mac."))
        }
        guard let rawID = request.arguments["id"]?.string, !rawID.isEmpty else {
            return .failed(MCPToolError("recording_get requires an \"id\" string argument."))
        }
        guard let id = UUID(uuidString: rawID) else {
            return .failed(MCPToolError("\"id\" is not a valid identifier: \"\(rawID)\"."))
        }

        let stored: [CallRecording]
        do {
            stored = try recordings.readAll()
        } catch {
            return .failed(MCPToolError("Reading the call recordings failed: \(error)."))
        }

        guard let recording = stored.first(where: { $0.id == id }) else {
            return .failed(MCPToolError(
                "No call recording with id \(rawID). Call recordings_list to see what is stored."
            ))
        }

        let payload = MCPHistoryPayload.recording(recording)
        return .text(payload.text, structured: payload.structured)
    }

    // MARK: - Общий разбор аргументов

    /// Окно и предел выборки — общие у трёх списков (см. каталог: три разных способа сказать
    /// «последние двадцать записей за август» означали бы, что агент разбирается с каждым
    /// списком заново).
    private struct Selection {
        let limit: Int
        let window: MCPHistoryLogic.Window
    }

    private func selection(from request: MCPWireRequest) -> Result<Selection, MCPHistoryLogic.ArgumentError> {
        let limit: Int
        switch MCPHistoryLogic.limit(from: request.arguments["limit"]) {
        case .success(let value): limit = value
        case .failure(let error): return .failure(error)
        }

        switch MCPHistoryLogic.window(
            since: request.arguments["since"], until: request.arguments["until"]
        ) {
        case .success(let window): return .success(Selection(limit: limit, window: window))
        case .failure(let error): return .failure(error)
        }
    }
}
