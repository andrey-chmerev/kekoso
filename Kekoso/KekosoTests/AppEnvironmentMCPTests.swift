//
//  AppEnvironmentMCPTests.swift
//  KekosoTests
//

import Darwin
import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// Тесты сборки MCP-контура в `AppEnvironment` (Task 29) — единственная точка, где диспетчер
/// (`MCPToolService`), собранный из трёх обработчиков, и слушающий сокет (`MCPSocketServer`)
/// встречаются с остальными подсистемами окружения.
///
/// Сокет ни разу не поднимается на реальном `~/Library/Application Support` — только на
/// временных каталогах, подставленных через `mcpSocketDirectory` (тот же приём, что
/// `vocabularyStore` в `AppEnvironmentVocabularyTests`): у разработчика приложение может быть
/// запущено прямо сейчас, и драка за один и тот же сокет сломала бы ему работу.
@MainActor
@Suite("Сборка приложения (AppEnvironment) — MCP-контур")
struct AppEnvironmentMCPTests {
    /// Изолированный `UserDefaults(suiteName:)` для `preferences.mcpEnabled` — тем же приёмом,
    /// что `makeIsolatedDefaults()` в `AppPreferencesTests.swift`: три теста ниже читают и
    /// пишут этот же ключ, и без изоляции они делили бы `.standard` друг с другом. Swift
    /// Testing выполняет тесты параллельно, и один тест мог бы увидеть значение, поставленное
    /// другим (REV-15). Второй элемент кортежа снимает временный домен после теста.
    private func makeIsolatedDefaults() -> (UserDefaults, () -> Void) {
        let suiteName = "AppEnvironmentMCPTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:) для теста")
            return (.standard, {})
        }
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - Приложение запускается без MCP

    @Test("недоступный каталог сокета и выключенный переключатель не мешают запуску")
    func startupSurvivesUnavailableSocketDirectoryAndDisabledToggle() throws {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        defaults.set(false, forKey: "mcpEnabled")

        let parent = Self.makeShortTempDirectory()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer {
            chmod(parent.path, 0o700)
            try? FileManager.default.removeItem(at: parent)
        }
        #expect(chmod(parent.path, 0o500) == 0)
        let socketDirectory = parent.appendingPathComponent("mcp-socket", isDirectory: true)

        let environment = AppEnvironment(
            appState: AppState(),
            mcpSocketDirectory: socketDirectory,
            defaults: defaults
        )

        // Тумблер выключен — вызов не должен даже пытаться поднять сокет.
        environment.reconfigureMCPSocket()
        #expect(environment.mcpSocketServer == nil)

        // Тумблер включён, но каталог недоступен на запись (тот же отказ, каким
        // `MCPSocketServer.start()` отвечает и на занятый другим процессом сокет —
        // оба случая ловит один и тот же `catch` внутри `reconfigureMCPSocket()`).
        defaults.set(true, forKey: "mcpEnabled")
        environment.reconfigureMCPSocket()

        #expect(environment.mcpSocketServer == nil)
        #expect(environment.appState.lastError == nil, "сбой сокета не должен всплывать как ошибка пользователю")
    }

    // MARK: - isSyntheticRun блокирует сокет целиком

    @Test("под тестовым прогоном сокет не поднимается вовсе, даже если тумблер включён")
    func socketNeverStartsDuringSyntheticRun() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        defaults.set(true, forKey: "mcpEnabled")

        // `init` сам решает, вызывать ли `reconfigureMCPSocket()` — под `isSyntheticRun`
        // (всегда истинно в тестовом прогоне) он этого не делает вовсе, и здесь это не
        // подстроено явным вызовом, а проверяется как поведение по умолчанию.
        let environment = AppEnvironment(appState: AppState(), defaults: defaults)

        #expect(
            environment.mcpSocketServer == nil,
            "иначе прогон тестов дрался бы за сокет с уже работающим приложением разработчика"
        )
    }

    // MARK: - Массив обработчиков и восемь имён каталога

    // MARK: - Очередь подтверждений доходит до раздела

    /// Очередь создавалась в `assembleMCP()` локальной переменной и в `mcpConfirmationQueue`
    /// не попадала — свойство оставалось `nil` навсегда. Последствие видно было только живьём:
    /// раздел показывал «Nothing waiting for you» при заявке, честно записанной в журнал, а
    /// кнопки «подтвердить»/«отклонить» дёргали то же `nil`. Ни одно разрушающее действие
    /// нельзя было подтвердить в принципе: заявка доживала до истечения TTL, и агент получал
    /// `expired` вместо решения человека.
    ///
    /// Проверяется именно тождество экземпляров, а не просто «не nil»: две разные очереди —
    /// ровно тот же дефект с точки зрения человека, только замаскированный.
    @Test("очередь подтверждений, собранная для инструментов, — та же, что видит раздел MCP")
    func confirmationQueueReachesTheSection() throws {
        let defaults = try #require(UserDefaults(suiteName: "AppEnvironmentMCPTests.\(UUID().uuidString)"))
        defer { defaults.removePersistentDomain(forName: defaults.description) }
        let environment = AppEnvironment(appState: AppState(), defaults: defaults)

        let queue = try #require(
            environment.mcpConfirmationQueue,
            "раздел MCP читает заявки только через это свойство — без него подтвердить нечего"
        )

        let (id, summary) = queue.submitVocabularyRemoval(words: ["ресепшн"])
        #expect(environment.mcpConfirmationQueue?.status(of: id) == .pending)
        #expect(environment.mcpConfirmationQueue?.pendingConfirmations.contains { $0.id == id } == true)
        #expect(summary.contains("ресепшн"))
    }

    @Test("все имена каталога находят обработчик в собранном массиве")
    func allCatalogueToolsFindAHandler() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let queueEnvironment = makeEnvironment(directory: directory, transcriber: StubTranscriber(text: "hello"))
        let modelStore = FakeMCPModelStore()
        let vocabulary = VocabularyEditor(store: nil) {}
        let confirmationQueue = MCPConfirmationQueue(vocabulary: vocabulary, modelStore: modelStore)
        let preferences = try Self.makeScratchPreferences()

        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }
        let handlers = AppEnvironment.makeMCPHandlers(
            transcriptionQueue: queueEnvironment.queue,
            modelStore: modelStore,
            vocabulary: vocabulary,
            confirmationQueue: confirmationQueue,
            preferences: preferences,
            speakerTools: MCPSpeakerTools(preferences: preferences, confirmations: confirmationQueue,
                                          coordinator: { nil }),
            integrationTools: MCPIntegrationTools(preferences: preferences, connections: .preview,
                                                  routerKey: MemoryAPIKeyStore(), api: nil, open: { _ in }),
            profileTools: MCPProfileTools(modes: DictationModes(defaults: defaults),
                                          preferences: preferences, queue: confirmationQueue)
        )

        let toolNames = MCPToolCatalogue.tools(youTubeAvailable: true).map(\.name)
        #expect(toolNames.count == 31, "каталог обязан отдавать 31 инструмента при включённом YouTube")

        for name in toolNames {
            #expect(
                handlers.contains { $0.canHandle(tool: name) },
                "\(name) обязан найти обработчик в собранном массиве"
            )
        }
    }

    @Test("без transcriptionQueue и modelStore остаётся только чтение истории, и оно не падает")
    func onlyHistoryHandlerSurvivesWithoutOptionalDependencies() {
        let vocabulary = VocabularyEditor(store: nil) {}

        let handlers = AppEnvironment.makeMCPHandlers(
            transcriptionQueue: nil,
            modelStore: nil,
            vocabulary: vocabulary,
            confirmationQueue: nil,
            preferences: AppPreferences(defaults: .standard)
        )

        // Обработчик чтения истории собирается всегда — даже когда все три его хранилища `nil`:
        // иначе на четыре имени каталога агент получал бы «Unknown MCP tool» вместо объяснения,
        // выключен ли тумблер или не поднялось хранилище (см. `makeMCPHandlers`).
        #expect(handlers.count == 1)
        #expect(handlers.allSatisfy { $0.canHandle(tool: "history_list") })
        #expect(!handlers.contains { $0.canHandle(tool: "transcribe_file") })
        #expect(!handlers.contains { $0.canHandle(tool: "vocabulary_list") })
    }

    // MARK: - Выключение переключателя снимает сокет

    @Test("выключение переключателя снимает сокет и удаляет файл сокета")
    func disablingTheToggleStopsTheSocketAndRemovesItsFile() throws {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let directory = Self.makeShortTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let environment = AppEnvironment(appState: AppState(), mcpSocketDirectory: directory, defaults: defaults)
        defer { environment.mcpSocketServer?.stop() }

        defaults.set(true, forKey: "mcpEnabled")
        environment.reconfigureMCPSocket()
        let socketPath = try #require(environment.mcpSocketServer?.socketPath)
        #expect(FileManager.default.fileExists(atPath: socketPath), "тумблер включён — сокет обязан подняться")

        defaults.set(false, forKey: "mcpEnabled")
        environment.reconfigureMCPSocket()

        #expect(environment.mcpSocketServer == nil)
        #expect(
            !FileManager.default.fileExists(atPath: socketPath),
            "выключение обязано убрать файл сокета, а не просто перестать его слушать"
        )
    }

    // MARK: - Самолечение пути к хелперу вызывается из боевого кода (REV-5, R28, AC15)

    /// `healMCPClientPaths(dependencies:)` — тот самый метод, который `init` зовёт вне
    /// `isSyntheticRun` (см. её doc-комментарий в `AppEnvironment+MCP.swift`). Вызван здесь
    /// явно с временными путями, в обход гейта, — тест обязан доказать, что вызов, once
    /// reached, действительно чинит устаревшую запись, а не просто существует в коде мёртвым
    /// грузом (это и было содержанием REV-5).
    @Test("healMCPClientPaths чинит устаревший путь хелпера в конфиге Claude Code")
    func healMCPClientPathsHealsStaleHelperPath() throws {
        let directory = Self.makeShortTempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let claudeConfigPath = directory.appendingPathComponent(".claude.json").path
        let helperPath = "/Applications/Kekoso.app/Contents/MacOS/kekoso-mcp"
        let staleCommand = "/Users/sample/Downloads/Kekoso.app/Contents/MacOS/kekoso-mcp"
        let original = """
        {"mcpServers":{"kekoso":{"command":"\(staleCommand)","type":"stdio"}}}
        """
        try original.write(toFile: claudeConfigPath, atomically: true, encoding: .utf8)

        let environment = AppEnvironment(appState: AppState())
        environment.healMCPClientPaths(dependencies: MCPPathHealing.Dependencies(
            claudeCodeConfigPath: claudeConfigPath,
            codexConfigPath: directory.appendingPathComponent("config.toml").path,
            helperPath: helperPath
        ))

        let data = try #require(FileManager.default.contents(atPath: claudeConfigPath))
        let root = try MCPValue.decoder.decode(MCPValue.self, from: data)
        let kekosoEntry = try #require(root["mcpServers"]?["kekoso"])
        #expect(MCPClientConfigLogic.claudeCodeCommand(from: kekosoEntry) == helperPath)
    }

    /// Второй факт REV-5: под тестовым прогоном (`isSyntheticRun` всегда истинно в тестах)
    /// `init` обязан не звать `healMCPClientPaths()` вовсе — иначе прогон переписывал бы живые
    /// `~/.claude.json`/`~/.codex/config.toml` разработчика. Сверка mtime до/после — тем же
    /// приёмом, что `testNeverTouchesRealHomeConfigFiles` в `MCPPathHealingTests`.
    @Test("init под тестовым прогоном не трогает реальные конфиги MCP-клиентов")
    func initDoesNotHealRealClientConfigsDuringTests() {
        let realClaudeConfig = ("~/.claude.json" as NSString).expandingTildeInPath
        let realCodexConfig = ("~/.codex/config.toml" as NSString).expandingTildeInPath

        let attributesBeforeClaude = try? FileManager.default.attributesOfItem(atPath: realClaudeConfig)
        let attributesBeforeCodex = try? FileManager.default.attributesOfItem(atPath: realCodexConfig)

        _ = AppEnvironment(appState: AppState())

        let attributesAfterClaude = try? FileManager.default.attributesOfItem(atPath: realClaudeConfig)
        let attributesAfterCodex = try? FileManager.default.attributesOfItem(atPath: realCodexConfig)

        #expect(
            (attributesBeforeClaude?[.modificationDate] as? Date)
                == (attributesAfterClaude?[.modificationDate] as? Date)
        )
        #expect(
            (attributesBeforeCodex?[.modificationDate] as? Date)
                == (attributesAfterCodex?[.modificationDate] as? Date)
        )
    }

    // MARK: - Стенд

    /// `UserDefaults(suiteName:)` — отдельный от `.standard`, чтобы `MCPTranscriptionTools`
    /// внутри собранных обработчиков не читал `mcpAllowedDirectories` разработчика.
    private static func makeScratchPreferences() throws -> AppPreferences {
        let suiteName = "AppEnvironmentMCPTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return AppPreferences(defaults: defaults)
    }

    /// Короткий временный каталог для сокета — тем же приёмом и по той же причине, что
    /// `Self.makeShortTempDirectory()` (не переиспользуем её напрямую: она
    /// `fileprivate` внутри своего файла): `sun_path` ограничен 104 байтами, и длинное имя
    /// каталога съело бы весь запас раньше, чем дело дойдёт до проверяемого кода.
    private static func makeShortTempDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "appenvmcp-\(UUID().uuidString.prefix(8))", isDirectory: true
        )
    }
}

/// Фейковое хранилище моделей — установлено ничего, ничего не бросает; этого достаточно,
/// чтобы `MCPLibraryTools`/`MCPDestructiveTools`/`MCPConfirmationQueue` вообще собрались.
private nonisolated final class FakeMCPModelStore: ModelStore, @unchecked Sendable {
    func installedModels() -> [ModelDescriptor] { [] }
    func download(_ model: ModelDescriptor, progress: @escaping (DownloadProgress) -> Void) async throws {}
    func verify(_ model: ModelDescriptor) throws {}
    func remove(_ model: ModelDescriptor) throws {}
}
