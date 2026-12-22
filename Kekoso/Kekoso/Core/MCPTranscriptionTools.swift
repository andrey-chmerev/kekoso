//
//  MCPTranscriptionTools.swift
//  Kekoso
//

import Combine
import Foundation
import KekosoMCPKit

/// Обработчик `transcribe_file`/`transcribe_url` (R7, R8, R9) — тот же путь, что видит раздел
/// Transcribe: постановка идёт в ту же `TranscriptionQueue`, теми же `JobSource`/`TranscriptionJob`,
/// второго конвейера распознавания этот тип не заводит.
///
/// Отдельный тип, реализующий `MCPToolHandling`, а не расширение `MCPToolService` — намеренно:
/// соседняя задача этой же волны параллельно заводит второй обработчик каталога (словарь и
/// библиотека моделей), и общий `switch` по именам внутри диспетчера стал бы единственным
/// файлом, который обе задачи правят одновременно, — конфликт слияния вместо параллельной
/// работы (см. doc-комментарий `MCPToolHandling` про композицию вместо разветвления).
///
/// **Файл читает процесс приложения, а не хелпер `kekoso-mcp`.** `MCPToolService.handle(_:progress:)`
/// зовётся уже внутри Kekoso.app — хелпер лишь переслал запрос по сокету и в чтении файла не
/// участвует. Это не стилистика: TCC-ответственность наследуется дочерними процессами, и открой
/// файл сам хелпер — разрешение спросилось бы **от имени Claude Code**, а запись легла бы на
/// него, отвязав право доступа от приложения, которое им реально пользуется, — третий
/// независимый довод за тонкий хелпер (research.md, Pitfall 3). `open(2)` на путь агента
/// вызывается прямо здесь, синхронно, до постановки в очередь.
@MainActor
final class MCPTranscriptionTools: MCPToolHandling {
    private let queue: TranscriptionQueue
    private let preferences: AppPreferences
    private let resolveHost: (String) -> [String]
    private let fileOpener: (String) -> Int32
    private let confirmationQueue: MCPConfirmationQueue?

    /// - Parameters:
    ///   - queue: очередь раздела Transcribe — второй не заводится, вызывающий обязан передать
    ///     ту же, что видит UI (R8, R9).
    ///   - preferences: источник `mcpAllowedDirectories`, allowlist `MCPPathPolicy`.
    ///   - resolveHost: резолвер хоста для `MCPURLPolicy.decide` — параметром, тем же приёмом,
    ///     каким сама `decide` принимает `resolve`: тест подставляет «это имя резолвится в
    ///     приватный адрес» без обращения к настоящему DNS. По умолчанию — системный резолвер.
    ///   - fileOpener: открывает путь агента, отдавая дескриптор — по умолчанию `open(_:O_RDONLY)`.
    ///     Параметром, а не прямым вызовом изнутри функции: тест TOCTOU обязан подменить
    ///     символическую ссылку ровно в момент открытия, а не догадываться о паузе между
    ///     потоками — той гонки, которую правило проекта прямо запрещает писать в тестах.
    ///   - confirmationQueue: очередь подтверждений (R15, AC6) — когда путь отклонён
    ///     `MCPPathPolicy`, отказ уходит сюда как заявка (`submitPathAccessRequest`) вместо
    ///     немедленного `.denied`, а уже разрешённые прежде пути (`pathPermissions.grantedPaths`)
    ///     учитываются наравне с `mcpAllowedDirectories`. `nil` по умолчанию сохраняет прежнее
    ///     поведение — прямой отказ без права переспросить — до того, как вызывающий код решит
    ///     подключить очередь.
    init(
        queue: TranscriptionQueue,
        preferences: AppPreferences,
        resolveHost: @escaping (String) -> [String] = MCPURLPolicy.systemResolve,
        fileOpener: @escaping (String) -> Int32 = { open($0, O_RDONLY) },
        confirmationQueue: MCPConfirmationQueue? = nil
    ) {
        self.queue = queue
        self.preferences = preferences
        self.resolveHost = resolveHost
        self.fileOpener = fileOpener
        self.confirmationQueue = confirmationQueue
    }

    func canHandle(tool: String) -> Bool {
        tool == "transcribe_file" || tool == "transcribe_url"
    }

    func run(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        switch request.tool {
        case "transcribe_file":
            return await runTranscribeFile(request, progress: progress)
        case "transcribe_url":
            return await runTranscribeURL(request, progress: progress)
        default:
            return .failed(MCPToolError("MCPTranscriptionTools cannot handle tool \"\(request.tool)\"."))
        }
    }

    // MARK: - transcribe_file

    private func runTranscribeFile(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        guard let path = request.arguments["path"]?.string, !path.isEmpty else {
            return .failed(MCPToolError("Missing required argument \"path\"."))
        }

        // Границы по каталогам здесь нет намеренно (решение владельца продукта, 2026-08-28):
        // агент читает любой файл, доступный учётной записи человека, и подтверждение остаётся
        // только у разрушающих инструментов — удаления правила словаря и удаления модели.
        //
        // Прежде тут стоял allowlist каталогов с заявкой на подтверждение для всего, что вне
        // него. На практике задать этот список было негде — интерфейса у `mcpAllowedDirectories`
        // не существовало, — и единственным достижимым режимом оказался «спрашивать на каждый
        // файл, всегда», причём разрешение выдавалось на один конкретный файл и до перезапуска.
        // Механизм, который нельзя настроить, защищает не лучше, чем его отсутствие, зато делает
        // штатный сценарий неработающим. Убран целиком, а не оставлен выключенным: мёртвый код
        // с именем, обещающим проверку, опаснее честного её отсутствия.
        //
        // Чем ограничен доступ теперь: правами файловой системы самого пользователя и защитой
        // приватности macOS (TCC) — каталоги вроде Documents/Downloads система спросит у него
        // сама при первом обращении. Оставшийся риск назван прямо в описании инструмента
        // (`MCPToolCatalogue.transcribeFileTool`), чтобы и агент, и человек в разделе видели
        // его до вызова, а не узнавали по факту.
        let descriptor = fileOpener(path)
        guard descriptor >= 0 else {
            return .failed(MCPToolError("Could not open file at \"\(path)\"."))
        }
        close(descriptor)

        let language = LanguageCode.language(for: request.arguments["language"]?.string)
        return await transcribe(
            source: .file(URL(fileURLWithPath: path)),
            language: language,
            requestID: request.requestID,
            progress: progress
        )
    }

    // MARK: - transcribe_url

    private func runTranscribeURL(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        guard let urlString = request.arguments["url"]?.string, !urlString.isEmpty else {
            return .failed(MCPToolError("Missing required argument \"url\"."))
        }
        guard let url = URL(string: urlString) else {
            return .failed(MCPToolError("\"\(urlString)\" is not a valid URL."))
        }

        switch MCPURLPolicy.decide(url: url, resolve: resolveHost) {
        case .allowed:
            let language = LanguageCode.language(for: request.arguments["language"]?.string)
            return await transcribe(
                source: .link(url),
                language: language,
                requestID: request.requestID,
                progress: progress
            )
        case .rejected(let reason):
            return .failed(MCPToolError(urlRejectionMessage(reason)))
        }
    }

    private func urlRejectionMessage(_ reason: MCPURLPolicy.Reason) -> String {
        switch reason {
        case .scheme:
            return "The URL must use the https scheme."
        case .host:
            return "The URL host is not a supported YouTube domain (youtube.com, youtu.be)."
        case .unresolvedHost:
            return "The URL host name could not be resolved."
        case .privateAddress:
            return "The URL resolves to a private or local network address and was rejected."
        }
    }

    // MARK: - Постановка и ожидание (общий путь для файла и ссылки)

    /// Ставит источник в ту же очередь, что ведёт UI, и ждёт терминальный исход через канал
    /// завершения (`enqueue(_:language:completion:)`, Task 22), а не опросом `@Published jobs`.
    /// Прогресс идёт двумя независимыми путями в один и тот же колбэк `progress`: фазы задачи
    /// (`preparing`/`running`) — через подписку на `queue.$jobs`, а нетерминальная пауза ради
    /// диктовки — через сам канал завершения (`.waitingForDictation` не закрывает его, см.
    /// doc-комментарий `TranscriptionCompletion`) — иначе агент увидел бы не честное ожидание,
    /// а зависший без единого кадра прогресса вызов.
    ///
    /// **Отмена вызова (REV-7) останавливает саму работу, не только ответ.** Транспорт уже
    /// отменяет объемлющий `Task` (`AppEnvironment+MCP.swift`) и глушит кадры/ответ по уже
    /// отменённому `requestID` — но до этого места отмена была видна только как
    /// `Task.isCancelled`, а сама задача `TranscriptionQueue` продолжала бы молотить Neural
    /// Engine дальше в одиночку, никем не остановленная. `withTaskCancellationHandler` —
    /// единственный способ узнать об отмене, ожидая некэнселлируемую по своей природе
    /// `withCheckedContinuation`: сама континюация не бросает `CancellationError` и не
    /// разрешается по отмене (это её контракт), значит без обработчика отмены наблюдение
    /// `Task.isCancelled` осталось бы бесполезным здесь — некому было бы его проверить между
    /// постановкой в очередь и приходом терминального исхода. `onCancel` зовёт
    /// `queue.cancel(_:)` — тот же путь, каким живой человек нажимает крестик строки, и он же
    /// закрывает канал исходом `.cancelled` (см. `TranscriptionQueue.cancel(_:)`), так что
    /// континюация всё равно разрешается сама, штатным путём, а не второй, отдельной отменой.
    private func transcribe(
        source: JobSource,
        language: ASRLanguage?,
        requestID: String,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        var jobProgressSubscription: AnyCancellable?
        defer { jobProgressSubscription?.cancel() }

        let jobIDBox = MCPTranscribeJobIDBox()

        let completion: TranscriptionCompletion = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let job = queue.enqueue(source, language: language) { outcome in
                    switch outcome {
                    case .waitingForDictation:
                        progress(MCPWireProgress(
                            requestID: requestID,
                            fraction: 0,
                            message: "Waiting: dictation in progress"
                        ))
                    case .finished, .failed, .cancelled, .duplicate:
                        continuation.resume(returning: outcome)
                    }
                }

                guard let job else { return }
                jobIDBox.set(job.id)
                jobProgressSubscription = queue.$jobs
                    .compactMap { jobs in jobs.first(where: { $0.id == job.id }) }
                    .sink { updatedJob in
                        switch updatedJob.state {
                        case .preparing(let fraction):
                            progress(MCPWireProgress(
                                requestID: requestID, fraction: fraction, message: "Preparing audio"
                            ))
                        case .running(let fraction):
                            progress(MCPWireProgress(requestID: requestID, fraction: fraction, message: "Transcribing"))
                        case .waiting, .done, .failed, .cancelled:
                            break
                        }
                    }
            }
        } onCancel: { [weak queue] in
            // `guard let queue` до `Task`, а не `queue?.` внутри него (анти-паттерн проекта,
            // см. `TranscriptionQueue+Execution.swift`): захват слабой ссылки вложенным
            // конкурентным замыканием — гонка по самой ссылке, а не только по состоянию.
            guard let queue else { return }
            Task { @MainActor in
                guard let jobID = jobIDBox.value else { return }
                queue.cancel(jobID)
            }
        }

        return outcome(for: completion)
    }

    private func outcome(for completion: TranscriptionCompletion) -> MCPToolOutcome {
        switch completion {
        case .finished(let transcript):
            return successOutcome(for: transcript)
        case .failed(let reason):
            // Тот же путь и для «нет сети/видео недоступно» (одиннадцать случаев
            // `YouTubeAudioSourceError`, уже различённых текстом в `TranscriptionQueue.describe`),
            // и для «модель не установлена» (`FluidAudioFileTranscriber.verifyModelIsInstalled`,
            // чей текст прямо называет действие «install it in Models library»). `.failed`, а не
            // протокольная ошибка провода: агент читает `isError: true` с этим же текстом и
            // может сам исправиться — например, вызвать `model_install` (см. doc-комментарий
            // `MCPToolOutcome`).
            return .failed(MCPToolError(reason))
        case .cancelled:
            return .failed(MCPToolError("Transcription was cancelled before it completed."))
        case .duplicate:
            return .failed(MCPToolError(
                "This file or link is already queued or being transcribed; wait for that call to finish."
            ))
        case .waitingForDictation:
            // Недостижимо: `transcribe(source:...)` выше не резолвит континюацию этим случаем.
            return .failed(MCPToolError("Unexpected waiting-for-dictation outcome."))
        }
    }

    /// Оформляет успешный текст под `transcribe_file`/`transcribe_url` (см. doc-комментарий
    /// `MCPOutputLimit` — почему это не пагинация, а поднятый потолок плюс честное усечение).
    /// `transcriptPath` берётся из `writeOverflowFileIfNeeded(text:)`: `nil`, когда усечения
    /// не будет (текст короче потолка — писать нечего), рабочий путь — когда будет (REV-19:
    /// раньше здесь безусловно передавался `nil`, и агент получал сообщение «расшифровка ещё
    /// не сохранена на диск», хотя она сохранена — хвост терялся без права его достать).
    private func successOutcome(for transcript: Transcript) -> MCPToolOutcome {
        let segments = transcript.segments.map(\.stored)
        let text = SpeakerLogic.dialogue(segments, original: transcript.text)
        let overflowPath = writeOverflowFileIfNeeded(text: text)
        let shaped = MCPOutputLimit.shape(text: text, transcriptPath: overflowPath)
        guard let truncationInfo = shaped.structuredContent else {
            var fields: [String: MCPValue] = [
                "text": .string(text),
                "segments": .array(segments.map(\.mcpValue))
            ]
            if text != transcript.text { fields["plainText"] = .string(transcript.text) }
            return .text(shaped.text, structured: .object(fields))
        }
        return .text(shaped.text, structured: truncationInfo)
    }

    /// Пишет полный текст расшифровки в отдельный файл рядом с хранилищем очереди
    /// (`queue.transcriptStore.fileURL`, см. её doc-комментарий), когда текст длиннее
    /// `MCPOutputLimit.maxCharacters` — единственный случай, когда `shape` его обрежет и агенту
    /// понадобится путь, откуда дочитать хвост (REV-19). Свой файл на строку, а не путь в общий
    /// `file-transcripts.jsonl`: та запись там не единственная, и агенту пришлось бы разбирать
    /// JSON Lines и искать свою строку по id ради простого чтения текста; отдельный файл
    /// читается как есть.
    ///
    /// `nil` в двух случаях: текст короче потолка (писать нечего — усечения не будет) или запись
    /// на диск не удалась (директория недоступна и т.п.) — тогда `shape` честно сообщает «ещё не
    /// сохранена на диск» вместо ссылки на несуществующий файл, а не притворяется, что путь есть.
    private func writeOverflowFileIfNeeded(text: String) -> String? {
        guard text.count > MCPOutputLimit.maxCharacters else { return nil }
        let directory = queue.transcriptStore.fileURL.deletingLastPathComponent()
        let overflowURL = directory.appendingPathComponent("mcp-overflow-\(UUID().uuidString).txt")
        do {
            try text.write(to: overflowURL, atomically: true, encoding: .utf8)
            return overflowURL.path
        } catch {
            return nil
        }
    }
}

/// Держит `id` задачи очереди, поставленной внутри `transcribe(source:...)`, для чтения из
/// `onCancel` замыкания `withTaskCancellationHandler` — тот параметр `@Sendable`, зовомый (в
/// общем случае) не на `MainActor`, куда изолирован сам `MCPTranscriptionTools`, а на том
/// потоке/контексте, что позвал `Task.cancel()` (см. doc-комментарий моста отмены в
/// `AppEnvironment+MCP.swift`). `NSLock`, тем же приёмом, что и `MCPPendingOutcome` там же:
/// запись происходит на `MainActor` сразу после `queue.enqueue(...)`, чтение — из-под отмены,
/// это два разных потока управления без общего актора между ними.
private final class MCPTranscribeJobIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var jobID: UUID?

    func set(_ id: UUID) {
        lock.lock()
        jobID = id
        lock.unlock()
    }

    var value: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return jobID
    }
}
