//
//  AppEnvironment+MCP.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit
import os

/// Сборка MCP-контура (R5-R23) в единственной точке сборки приложения — вынесена из
/// `AppEnvironment.swift` отдельным файлом тем же приёмом, что история, словарь и устройства
/// ввода (см. `AppEnvironment+History.swift`/`+Vocabulary.swift`/`+InputDevices.swift`):
/// основной файл окружения упирается в предел длины, который держит swiftlint.
///
/// Три подсистемы, три разные судьбы мягкого отсутствия. Диспетчер (`MCPToolService`) и
/// массив обработчиков собираются в `assembleMCP()` **всегда**, даже под `isSyntheticRun` —
/// сама сборка ничего не открывает на диске и в сети, и тест обязан увидеть её без единого
/// сокета. Сокет (`MCPSocketServer`) — ровно наоборот: живая подсистема с расписанием приёма
/// соединений, она подпадает под общее правило `AppEnvironment.isSyntheticRun` (см. её
/// doc-комментарий) и поднимается только через `reconfigureMCPSocket()`, вызванную из `init`
/// вне тестового прогона. Между ними — очередь подтверждений разрушающих инструментов
/// (`MCPConfirmationQueue`): она создаётся в `assembleMCP()` и тут же кладётся в
/// `mcpConfirmationQueue`, потому что её читают двое — обработчики разрушающих инструментов
/// и раздел MCP, где человек по ней и принимает решение.
extension AppEnvironment {
    // MARK: - Сборка диспетчера (R19-R23)

    /// Собирает `MCPToolService` из уже собранных подсистем окружения — вызывается из `init`
    /// безусловно, независимо от `isSyntheticRun` (см. doc-комментарий типа выше).
    func assembleMCP() {
        let vocabulary = VocabularyEditor(store: vocabularyStore) { [weak self] in
            self?.reloadVocabulary()
        }
        let confirmationQueue = modelStore.map { MCPConfirmationQueue(vocabulary: vocabulary, modelStore: $0) }

        // Та же очередь обязана быть видна разделу MCP, а не только обработчикам инструментов.
        // Пока это присваивание отсутствовало, `mcpConfirmationQueue` оставалось `nil` навсегда:
        // раздел показывал «Nothing waiting for you» при живой заявке в журнале, а кнопки
        // «подтвердить»/«отклонить» дёргали то же `nil` и не делали ничего. То есть ни одно
        // разрушающее действие нельзя было подтвердить в принципе — заявка молча доживала до
        // истечения TTL, и агент получал `expired` вместо решения человека.
        mcpConfirmationQueue = confirmationQueue

        mcpToolService = MCPToolService(
            handlers: Self.makeMCPHandlers(
                transcriptionQueue: transcriptionQueue,
                modelStore: modelStore,
                vocabulary: vocabulary,
                confirmationQueue: confirmationQueue,
                preferences: preferences,
                vocabularyChangeNotice: mcpVocabularyNotice,
                // `history` в окружении объявлена узким протоколом записи (`TranscriptStoring`) —
                // ровно тем, что нужно конвейеру диктовки. Чтению нужен другой, тоже узкий,
                // протокол; приведение возвращает `nil`, если тест подставил хранилище, которое
                // читать не умеет, — тот же приём, что у `mcpVocabularyNotice` ниже.
                history: history as? any TranscriptHistoryReading,
                transcripts: fileTranscriptStore,
                recordings: recordingStore,
                speakerTools: MCPSpeakerTools(preferences: preferences, confirmations: confirmationQueue,
                                              coordinator: { [weak self] in self?.callRecording }),
                integrationTools: MCPIntegrationTools(
                    preferences: preferences, connections: providerConnections,
                    routerKey: translation.apiKeyStore, api: translation.api,
                    open: { [weak self] in self?.pendingIntegration = $0 }
                ),
                profileTools: MCPProfileTools(
                    modes: dictationModes, preferences: preferences, queue: confirmationQueue,
                    configurationFailure: dictationRewriter.configurationFailure,
                    shortcutsChanged: { [weak self] in
                        guard let self, self.shortcutRecordingSafetyTimer == nil else { return }
                        self.hotkey.configure(bindings: self.preferences.shortcuts)
                    }
                )
            ),
            preferences: preferences,
            journal: mcpCallJournal
        )
    }

    /// Единственное место во всём контуре, где имена каталога
    /// (`MCPToolCatalogue.tools(youTubeAvailable:)`) сходятся с типами, реализующими
    /// `MCPToolHandling`. Статический и явно параметризованный, а не читающий `self`: тест
    /// обязан проверить это соответствие без полной сборки `AppEnvironment` — под
    /// `isSyntheticRun` `transcriptionQueue` не поднимается никогда (см. её doc-комментарий),
    /// и только так тест видит группу `transcribe_file`/`transcribe_url` вообще собранной.
    ///
    /// Мягкое отсутствие здесь стоит на уровне групп обработчиков, а не отдельных
    /// инструментов: без `transcriptionQueue` группа файлов/ссылок просто не входит в массив
    /// (агент получит честное «Unknown MCP tool» от `MCPToolService.handle(_:progress:)`, а не
    /// крех приложения); без `modelStore` то же самое для библиотеки моделей и разрушающих
    /// инструментов — `MCPLibraryTools`/`MCPDestructiveTools` требуют его напрямую. Словарь
    /// (`vocabularyStore`) ничего здесь не гейтит: `VocabularyEditor` уже сам мягко
    /// отсутствует внутри (см. её doc-комментарий).
    static func makeMCPHandlers(
        transcriptionQueue: TranscriptionQueue?,
        modelStore: ModelStore?,
        vocabulary: VocabularyEditing,
        confirmationQueue: MCPConfirmationQueue?,
        preferences: AppPreferences,
        vocabularyChangeNotice: (any MCPVocabularyChangeNotifying)? = nil,
        history: (any TranscriptHistoryReading)? = nil,
        transcripts: (any FileTranscriptStoring)? = nil,
        recordings: (any RecordingStoring)? = nil,
        speakerTools: MCPSpeakerTools? = nil,
        integrationTools: MCPIntegrationTools? = nil,
        profileTools: MCPProfileTools? = nil
    ) -> [any MCPToolHandling] {
        var handlers: [any MCPToolHandling] = []
        if let transcriptionQueue {
            // Очередь подтверждений передаётся сюда обязательно: без неё инструмент
            // сваливается в прямой отказ, и запрос разрешения на конкретный путь (R15/AC6)
            // в живом приложении просто не работает — человек никогда не увидит заявку.
            handlers.append(MCPTranscriptionTools(
                queue: transcriptionQueue,
                preferences: preferences,
                confirmationQueue: confirmationQueue
            ))
        }
        if let modelStore, let confirmationQueue {
            handlers.append(MCPLibraryTools(
                vocabulary: vocabulary,
                modelStore: modelStore,
                // Уведомление о правке словаря агентом — решение владельца продукта по
                // находке ревью: подтверждения не вводим, но тихой подмены быть не должно.
                // Приходит параметром, а не читается с `self.recordingNotices` напрямую: эта
                // функция статическая и тестируется без полной сборки `AppEnvironment` (см.
                // doc-комментарий выше), значит доступа к экземпляру у неё нет вовсе — вызывающая
                // сторона (`assembleMCP()`) уже сама гасит его под `isSyntheticRun`, передавая
                // `nil`, когда `recordingNotices` не поднят.
                vocabularyChangeNotice: vocabularyChangeNotice
            ))
            handlers.append(MCPDestructiveTools(queue: confirmationQueue))
        }

        // Чтение истории собирается ВСЕГДА, даже когда все три хранилища `nil`: обработчик
        // остаётся тем единственным местом, которое отвечает за четыре имени каталога, и без
        // него агент получал бы на них «Unknown MCP tool» — сообщение, из которого нельзя
        // понять, что инструмент существует, но хранилище не поднялось (или тумблер выключен).
        // Внутри он сам отвечает на каждый случай своим текстом (см. его doc-комментарий).
        //
        // Тумблер читается замыканием, а не снимком: человек переключает его, пока приложение
        // работает, и захваченное значение разрешало бы чтение по состоянию на момент запуска.
        // Захватывается сам `AppPreferences` (значимая обёртка над `UserDefaults`), а не
        // создаётся свежий внутри замыкания: так тест подставляет изолированный домен настроек
        // тем же параметром, каким подставляет остальные зависимости, и не пишет в `.standard`.
        handlers.append(MCPHistoryTools(
            history: history,
            transcripts: transcripts,
            recordings: recordings,
            isAccessEnabled: { preferences.mcpHistoryAccess }
        ))
        if let speakerTools { handlers.append(speakerTools) }
        if let profileTools {
            handlers.append(profileTools)
            handlers.append(MCPSetupTools(profiles: profileTools, detection: transcriptionQueue?.speakerDetection))
        }
        if let integrationTools { handlers.append(integrationTools) }
        return handlers
    }
}

// MARK: - Сборка раздела MCP (R22)

extension AppEnvironment {
    /// Единственная точка, где раздел MCP получает настоящий контур вместо своих собственных
    /// значений по умолчанию: реальную очередь подтверждений, реальный журнал вызовов и право
    /// у переключателя реально поднимать/гасить сокет.
    ///
    /// Поиск клиентов, сравнение их конфигов и установка (`MCPClientLocator`/
    /// `MCPClientConfigLogic`/`MCPClientInstaller`) остаются на значениях по умолчанию самого
    /// `MCPView.init` — эти три подсистемы уже самодостаточны и не зависят от `AppEnvironment`,
    /// оборачивать их здесь ещё раз значило бы дублировать сборку без всякой пользы.
    func makeMCPView() -> MCPView {
        MCPView(
            setMCPEnabled: { [weak self] newValue in
                // Тот же приём записи, что и в `MCPView.init` по умолчанию: `AppPreferences`
                // читает/пишет прямо в `UserDefaults.standard`, поэтому свежий экземпляр здесь
                // не нужен для того, чтобы значение дошло до диска — он нужен лишь синтаксически,
                // тип не даёт присвоить поле сохранённому `self?.preferences` (`let`).
                var preferences = AppPreferences()
                preferences.mcpEnabled = newValue
                self?.reconfigureMCPSocket()
            },
            integrationAccessProvider: { [preferences] in preferences.mcpIntegrationAccess },
            setIntegrationAccess: { [weak self, preferences] value in
                var current = preferences
                current.mcpIntegrationAccess = value
                if !value { self?.pendingIntegration = nil }
            },
            profileAccessProvider: { [preferences] in preferences.mcpProfileAccess },
            setProfileAccess: { [preferences] value in
                var current = preferences
                current.mcpProfileAccess = value
            },
            pendingConfirmations: { [weak self] in self?.mcpConfirmationQueue?.pendingConfirmations ?? [] },
            confirmationStatus: { [weak self] id in self?.mcpConfirmationQueue?.status(of: id) ?? .unknown },
            confirmConfirmation: { [weak self] id in try self?.mcpConfirmationQueue?.confirm(id: id) },
            denyConfirmation: { [weak self] id in self?.mcpConfirmationQueue?.deny(id: id) },
            journalEntries: { [weak self] in self?.mcpCallJournal.entries ?? [] }
        )
    }
}

// MARK: - Самолечение пути к хелперу в конфигах клиентов (R28, AC15)

extension AppEnvironment {
    /// Единственный боевой вызов `MCPPathHealing.healAll()` — чинит расхождение между записью
    /// `kekoso`, уже лежащей в `~/.claude.json`/`~/.codex/config.toml`, и фактическим путём к
    /// хелперу после переезда приложения (см. doc-комментарий `MCPPathHealing`).
    ///
    /// Вызывается из `init`, только если не `isSyntheticRun` — тем же приёмом и по той же
    /// причине, что `reconfigureMCPSocket()`: тестовый прогон не имеет права переписывать живые
    /// конфиги разработчика. `dependencies` параметризован (по умолчанию — реальные пути и
    /// `MCPView.defaultHelperPath`) ради того же шва, каким параметризован `makeMCPHandlers(...)`
    /// выше: тест обязан проверить, что вызов действительно чинит устаревший путь, не поднимая
    /// полный `isSyntheticRun`-обход и не трогая `~/.claude.json`/`~/.codex/config.toml`
    /// разработчика.
    ///
    /// Параметр — `nil` по умолчанию, а не готовый `MCPPathHealing.Dependencies(...)` со
    /// значением по умолчанию, вычисленным прямо в списке параметров: `MCPView.defaultHelperPath`
    /// — MainActor-изолированное статическое свойство (тип вида по умолчанию наследует
    /// изоляцию проекта), а выражения значений по умолчанию параметров компилятор проверяет вне
    /// изоляции метода, к которому они принадлежат, даже когда сам метод — `@MainActor` (REV-18).
    /// Внутри тела метода эта же изоляция уже есть, поэтому настоящий путь по умолчанию собирается
    /// здесь, а не в сигнатуре.
    func healMCPClientPaths(dependencies: MCPPathHealing.Dependencies? = nil) {
        let resolvedDependencies = dependencies ?? MCPPathHealing.Dependencies(
            claudeCodeConfigPath: MCPClientKind.claudeCode.configPath,
            codexConfigPath: MCPClientKind.codex.configPath,
            helperPath: MCPView.defaultHelperPath
        )
        let outcomes = MCPPathHealing(dependencies: resolvedDependencies).healAll()
        for (client, outcome) in outcomes {
            switch outcome {
            case .healed(let previousCommand):
                let message = "mcp helper path healed for \(client.displayName): was \(previousCommand)"
                logger.info("\(message, privacy: .public)")
            case .failed(let reason):
                let message = "mcp helper path healing failed for \(client.displayName): \(reason)"
                logger.error("\(message, privacy: .public)")
            case .alreadyUpToDate, .notInstalled, .foreignEntry:
                break
            }
        }
    }
}

/// Тот же уведомитель, что показывает границы записи, но увиденный через узкий протокол
/// правок словаря.
///
/// Отдельного хранимого свойства нет намеренно: объект один и тот же, а два поля на один
/// объект в точке сборки читались бы как две независимые зависимости. Приведение возвращает
/// `nil`, если тест подставил уведомитель, который про словарь ничего не знает, — это и есть
/// желаемое поведение, а не потеря.
extension AppEnvironment {
    var mcpVocabularyNotice: (any MCPVocabularyChangeNotifying)? {
        recordingNotices as? any MCPVocabularyChangeNotifying
    }
}

// MARK: - Сокет MCP (R5)

extension AppEnvironment {
    /// Поднимает или снимает сокет MCP по значению `preferences.mcpEnabled`.
    ///
    /// Вызывается из `init`, если не `isSyntheticRun`, и обязана вызываться повторно, когда
    /// человек переключил тумблер в разделе настроек MCP: выключение обязано погасить уже
    /// поднятый сокет тут же, а не после перезапуска — тем же приёмом, что
    /// `reconfigureFolderWatch()` применяет к наблюдателю за папкой.
    ///
    /// Идемпотентна в обе стороны: включённый тумблер поверх уже поднятого сокета не
    /// пересоздаёт его, выключенный поверх уже снятого — не падает. Недоступный каталог и
    /// занятый сокет — не крех: `MCPSocketServer.start()` кидает `ServerError`, здесь он
    /// только логируется, а `mcpSocketServer` остаётся `nil` — тот же приём мягкого
    /// отсутствия, каким `activateDictation()` встречает отсутствующую модель.
    func reconfigureMCPSocket() {
        guard preferences.mcpEnabled else {
            mcpSocketServer?.stop()
            mcpSocketServer = nil
            return
        }
        guard mcpSocketServer == nil else { return }
        guard let mcpSocketDirectory else {
            logger.error("mcp socket not started: the socket directory is unavailable")
            return
        }
        guard let mcpToolService else { return }

        let server = MCPSocketServer(
            socketDirectoryURL: mcpSocketDirectory,
            requestHandler: Self.makeMCPRequestHandler(toolService: mcpToolService)
        )
        do {
            try server.start()
            mcpSocketServer = server
        } catch {
            logger.error("mcp socket failed to start: \(String(describing: error), privacy: .public)")
        }
    }

    /// Каталог сокета по умолчанию — тот же `Application Support/{bundle id}/`, где уже лежат
    /// `history.jsonl`, `vocabulary.json` и `Models.noindex` (см. `TranscriptHistory`), а не
    /// отдельное поддерево ради одного файла сокета. `nil`, если Application Support
    /// недоступен — тот же приём мягкого отсутствия, что и у остальных хранилищ на диске.
    static func defaultMCPSocketDirectory() -> URL? {
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return nil
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        return appSupport.appendingPathComponent(bundleID, isDirectory: true)
    }
}

// MARK: - Мостик между сокетом и диспетчером

extension AppEnvironment {
    /// Оборачивает `@MainActor`-изолированный `MCPToolService.handle(_:progress:)` в
    /// синхронный `MCPSocketServer.RequestHandler`, зовомый с выделенного потока приёма, не с
    /// главного актора (см. doc-комментарий `MCPSocketServer`).
    ///
    /// `DispatchSemaphore`, а не `RunLoop.current.run(...)`: поток приёма создан специально
    /// под этот вызов (`MCPSocketServer.serve`) и не разделяется ни с чем ещё — блокировка на
    /// нём не крадёт время у кооперативного пула Swift Concurrency (тот же довод, каким сам
    /// сервер обосновывает выделенный `Thread` вместо `Task`).
    ///
    /// Прогресс мидфлайт (`MCPWireProgress`) идёт колбэком `MCPSocketServer.RequestHandler`
    /// прямиком в `MCPToolService.handle(_:progress:)` — сервер сам сериализует запись этих
    /// кадров с записью финального ответа (см. doc-комментарий `MCPSocketServer.serve`), так
    /// что этому мостику остаётся только передать колбэк дальше, не заводя собственной очереди.
    ///
    /// **Отмена (REV-1).** Третий параметр `RequestHandler` — регистрация колбэка отмены;
    /// здесь это ровно `task.cancel()` того самого `Task`, что исполняет `toolService.handle`.
    /// Регистрация происходит синхронно, до `semaphore.wait()`, — то есть до того, как этот
    /// поток приёма отдаст управление обратно `MCPSocketServer.handleFrame`, а значит и до
    /// того, как тот сможет получить кадр отмены для этого же `requestID` (кадр приходит новым
    /// соединением, но `MCPActiveCallRegistry.cancel` — синхронный вызов на общем для сервера
    /// `NSLock`, гонки по регистрации нет). Дальше `Task.cancel()` делает ровно то, что описано
    /// в контракте `MCPToolService.handle(_:progress:)`: `Task.isCancelled` становится наблюдаем
    /// изнутри `handler.run(_:progress:)` — обработчик инструмента волен проверять его в точках
    /// приостановки своей работы (см. план задачи; сами обработчики каталога — зона другой
    /// задачи и этим мостиком не меняются). Подавление дальнейших кадров прогресса/ответа при
    /// уже отменённом `requestID` — забота `MCPSocketServer` (`MCPActiveCallRegistry.isCancelled`),
    /// не этого моста: мост обязан лишь довести сигнал, а не решать, что делать с уже
    /// написанными в сокет байтами.
    static func makeMCPRequestHandler(toolService: MCPToolService) -> MCPSocketServer.RequestHandler {
        let box = MCPToolServiceBox(toolService)
        return { request, progress, registerCancellation in
            let pending = MCPPendingOutcome()
            let semaphore = DispatchSemaphore(value: 0)
            let task = Task { @MainActor in
                defer { semaphore.signal() }
                guard let toolService = box.toolService else {
                    pending.store(.failed(MCPToolError("Kekoso's MCP tool service is unavailable.")))
                    return
                }
                let outcome = await toolService.handle(request, progress: progress)
                pending.store(outcome)
            }
            registerCancellation { task.cancel() }
            semaphore.wait()
            return Self.wireResponse(for: pending.resolved, requestID: request.requestID)
        }
    }

    /// Переводит исход вызова инструмента в ответ провода тем же приёмом, каким
    /// `MCPHandshakeLogic.toolsValue(youTubeAvailable:)` кодирует `Codable`-значение в
    /// `MCPValue` через кодировщик самого провода, а не собирает JSON вручную второй раз.
    nonisolated static func wireResponse(for outcome: MCPToolOutcome, requestID: String) -> MCPWireResponse {
        let callResult = MCPDispatchLogic.result(for: outcome)
        guard let data = try? MCPValue.encoder.encode(callResult),
              let value = try? MCPValue.decoder.decode(MCPValue.self, from: data) else {
            return .result(requestID: requestID, .object(["content": .array([]), "isError": .bool(true)]))
        }
        return .result(requestID: requestID, value)
    }
}

/// Держит слабую ссылку на `MCPToolService` для передачи через `@Sendable`-замыкание
/// `MCPSocketServer.RequestHandler` — сам диспетчер `@MainActor`-изолирован и не `Sendable`,
/// но замыканию нужна только ссылка: вызов уходит на главный актор уже внутри самого
/// замыкания (`Task { @MainActor in ... }`).
private final class MCPToolServiceBox: @unchecked Sendable {
    weak var toolService: MCPToolService?
    init(_ toolService: MCPToolService) { self.toolService = toolService }
}

/// Передаёт исход вызова с главного актора обратно на поток приёма, который ждёт его
/// синхронно через `DispatchSemaphore` — тот же приём, что `ResponseFlag` в
/// `MCPSocketServerTests`, только несёт значение, а не флаг.
///
/// `nonisolated` явно: тип синхронизирован собственным `NSLock`, а не главным актором, и
/// обязан читаться/писаться с обеих сторон границы — из `@Sendable`-замыкания
/// `RequestHandler`, зовомого потоком приёма сокета, и из `Task { @MainActor in ... }` внутри
/// `makeMCPRequestHandler(toolService:)`. Без явной пометки тип унаследовал бы `@MainActor`
/// умолчанием проекта, и обращение к нему из потока приёма било бы предупреждением REV-18
/// («нельзя обратиться к main actor-изолированному члену вне изоляции»), хотя сам тип
/// специально построен так, чтобы быть безопасным вне главного актора.
private nonisolated final class MCPPendingOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: MCPToolOutcome?

    func store(_ value: MCPToolOutcome) {
        lock.lock()
        outcome = value
        lock.unlock()
    }

    /// Защитное значение вместо `!` — путь недостижим, пока `store(_:)` вызывается раньше
    /// `semaphore.signal()` (см. `makeMCPRequestHandler(toolService:)`).
    var resolved: MCPToolOutcome {
        lock.lock()
        defer { lock.unlock() }
        return outcome ?? .failed(MCPToolError("MCP dispatch did not produce an outcome before returning."))
    }
}
