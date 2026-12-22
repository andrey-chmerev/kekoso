//
//  MCPToolServiceTests.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// Тесты `MCPToolService` — диспетчер, переключатель доступа и журнал вызовов
/// (R19, R20, AC11, AC22, AC23).
///
/// Обработчики ниже отзываются на вымышленные имена инструментов (`fake_tool_alpha` и т. п.),
/// которых нет в `MCPToolCatalogue`, — нарочно: если бы сервис содержал свитч по именам
/// настоящего каталога, тест на маршрутизацию через `canHandle` не заметил бы этого, потому что
/// совпал бы с ним случайно. Вымышленные имена доказывают, что диспетчер не знает восьмёрку
/// имён и работает с любым обработчиком, который ему подсунут.
@Suite("MCPToolService — диспетчер, гейты, журнал")
struct MCPToolServiceTests {
    private let clientInfo = MCPClientInfo(name: "test-agent", version: "1.0")

    // MARK: - Фабрики

    private func makeRequest(tool: String, requestID: String = "req-1") -> MCPWireRequest {
        MCPWireRequest(clientInfo: clientInfo, tool: tool, arguments: .null, requestID: requestID)
    }

    private func makeService(
        mcpEnabled: Bool,
        handlers: [any MCPToolHandling] = [],
        journal: MCPCallJournal? = nil
    ) -> MCPToolService {
        let journal = journal ?? MCPCallJournal()
        let suiteName = "MCPToolServiceTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:) для теста")
            return MCPToolService(
                handlers: handlers,
                preferences: AppPreferences(),
                journal: journal
            )
        }
        var preferences = AppPreferences(defaults: defaults)
        preferences.mcpEnabled = mcpEnabled

        return MCPToolService(
            handlers: handlers,
            preferences: preferences,
            journal: journal
        )
    }

    // MARK: - Диспетчеризация через инжектированный массив (не свитч по именам)

    @Test("вызов доходит до обработчика, отобранного из инжектированного массива по canHandle(tool:)")
    func dispatchesThroughInjectedHandlers() async {
        let alpha = FakeToolHandler(toolName: "fake_tool_alpha", outcome: .text("alpha result", structured: nil))
        let beta = FakeToolHandler(toolName: "fake_tool_beta", outcome: .text("beta result", structured: nil))
        let service = makeService(mcpEnabled: true, handlers: [alpha, beta])

        let alphaOutcome = await service.handle(makeRequest(tool: "fake_tool_alpha"), progress: { _ in })
        let betaOutcome = await service.handle(makeRequest(tool: "fake_tool_beta"), progress: { _ in })

        guard case .text(let alphaText, _) = alphaOutcome, case .text(let betaText, _) = betaOutcome else {
            Issue.record("both calls were expected to succeed")
            return
        }
        #expect(alphaText == "alpha result")
        #expect(betaText == "beta result")
        #expect(alpha.runCallCount == 1)
        #expect(beta.runCallCount == 1)
    }

    @Test("неизвестное имя инструмента даёт отказ ошибкой, а не падение процесса")
    func unknownToolNameFails() async {
        let handler = FakeToolHandler(toolName: "fake_tool_alpha")
        let service = makeService(mcpEnabled: true, handlers: [handler])

        let outcome = await service.handle(makeRequest(tool: "no_such_tool"), progress: { _ in })

        guard case .failed(let error) = outcome else {
            Issue.record("expected .failed for an unknown tool name")
            return
        }
        #expect(error.message.contains("no_such_tool"))
        #expect(handler.runCallCount == 0)
    }

    // MARK: - Гейт переключателя (AC22)

    @Test("выключенный переключатель MCP отказывает вызову с указанием включить его в Kekoso")
    func disabledSwitchDeniesCall() async {
        let handler = FakeToolHandler(toolName: "fake_tool_alpha")
        let service = makeService(mcpEnabled: false, handlers: [handler])

        let outcome = await service.handle(makeRequest(tool: "fake_tool_alpha"), progress: { _ in })

        guard case .denied(.disabled(let reason)) = outcome else {
            Issue.record("expected .denied(.disabled) while mcpEnabled == false")
            return
        }
        #expect(reason.lowercased().contains("mcp"))
        #expect(reason.lowercased().contains("enable"))
        #expect(handler.runCallCount == 0)
    }

    // MARK: - Гейты на исполнение, не на список (защита от CVE-2026-46519)

    @Test("каталог инструментов не зависит от гейтов — они стоят только на исполнении вызова")
    func gatesDoNotAffectToolListing() async {
        // `tools/list` вообще не проходит через этот сервис: каталог отдаёт полный список
        // независимо от mcpEnabled. Отказ наступает только при попытке вызова.
        let tools = MCPToolCatalogue.tools(youTubeAvailable: true)
        #expect(tools.count == 31)
        #expect(tools.contains { $0.name == "transcribe_file" })

        let handler = FakeToolHandler(toolName: "transcribe_file")
        let service = makeService(mcpEnabled: false, handlers: [handler])
        let outcome = await service.handle(makeRequest(tool: "transcribe_file"), progress: { _ in })

        guard case .denied(.disabled) = outcome else {
            Issue.record("a tool present in the catalogue must still be denied at call time when disabled")
            return
        }
    }

    // MARK: - Журнал вызовов (R19, R20, AC23)

    @Test("каждый вызов оставляет в журнале время, имя клиента, инструмент и исход")
    func everyCallIsJournaled() async {
        let succeedingHandler = FakeToolHandler(toolName: "fake_tool_alpha", outcome: .text("ok", structured: nil))
        let journal = MCPCallJournal()
        let service = makeService(mcpEnabled: true, handlers: [succeedingHandler], journal: journal)

        _ = await service.handle(makeRequest(tool: "fake_tool_alpha", requestID: "req-a"), progress: { _ in })

        let deniedService = makeService(mcpEnabled: false, journal: journal)
        _ = await deniedService.handle(makeRequest(tool: "fake_tool_beta", requestID: "req-b"), progress: { _ in })

        #expect(journal.entries.count == 2)

        let successEntry = journal.entries[0]
        #expect(successEntry.clientName == "test-agent")
        #expect(successEntry.tool == "fake_tool_alpha")
        #expect(successEntry.outcome == .succeeded)

        let deniedEntry = journal.entries[1]
        #expect(deniedEntry.clientName == "test-agent")
        #expect(deniedEntry.tool == "fake_tool_beta")
        #expect(deniedEntry.outcome == .denied(.disabled(MCPToolService.disabledReason)))
    }

    @Test("журнал ограничен потолком записей и не растёт без границы")
    func journalIsCapped() async {
        let handler = FakeToolHandler(toolName: "fake_tool_alpha", outcome: .text("ok", structured: nil))
        let journal = MCPCallJournal()
        let service = makeService(mcpEnabled: true, handlers: [handler], journal: journal)

        for index in 0..<(MCPCallJournal.capacity + 10) {
            let request = makeRequest(tool: "fake_tool_alpha", requestID: "req-\(index)")
            _ = await service.handle(request, progress: { _ in })
        }

        #expect(journal.entries.count == MCPCallJournal.capacity)
    }

    // MARK: - Живучесть главного актора во время долгого вызова

    @Test("долгий инструмент не блокирует главный поток")
    func longRunningToolDoesNotBlockMainActor() async {
        let slowHandler = FakeToolHandler(toolName: "fake_tool_slow", outcome: .text("done", structured: nil))
        slowHandler.delayNanoseconds = 500_000_000
        let service = makeService(mcpEnabled: true, handlers: [slowHandler])

        // Проверка построена на ПОРЯДКЕ событий, а не на настенном таймере. Гонка с
        // фиксированным дедлайном давала бы ложные падения под нагрузкой параллельного
        // прогона: здоровая реализация не обязана уложиться в конкретные 300мс на занятой
        // машине. Порядок же не зависит от скорости — если главный актор занят синхронной
        // работой на всё время вызова, проба физически не может отметиться раньше ответа.
        let order = EventOrder()

        let callTask = Task {
            let outcome = await service.handle(makeRequest(tool: "fake_tool_slow"), progress: { _ in })
            order.record("call")
            return outcome
        }

        let probeTask = Task {
            await MainActor.run { order.record("probe") }
        }

        await probeTask.value
        _ = await callTask.value

        #expect(
            order.events.first == "probe",
            "главный актор был занят на всё время вызова: проба отметилась только после ответа"
        )
    }
}

// MARK: - Фейки

/// Фейковый обработчик одной группы инструментов MCP — тесты подставляют его в
/// `[any MCPToolHandling]` вместо `MCPTranscriptionTools`/`MCPLibraryTools`/`MCPDestructiveTools`,
/// которых ещё нет (следующие задачи плана).
private final class FakeToolHandler: MCPToolHandling {
    let toolName: String
    var outcomeToReturn: MCPToolOutcome
    var delayNanoseconds: UInt64 = 0
    private(set) var runCallCount = 0
    private(set) var lastRequest: MCPWireRequest?

    init(toolName: String, outcome: MCPToolOutcome = .text("ok", structured: nil)) {
        self.toolName = toolName
        self.outcomeToReturn = outcome
    }

    func canHandle(tool: String) -> Bool {
        tool == toolName
    }

    func run(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        runCallCount += 1
        lastRequest = request
        if delayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        progress(MCPWireProgress(requestID: request.requestID, fraction: 1, message: nil))
        return outcomeToReturn
    }
}

/// Регистратор порядка событий для проверки неблокирующего исполнения.
///
/// Отдельный тип, а не пара булевых флагов, потому что утверждение теста — про
/// последовательность, а не про факт: «проба успела до ответа» проверяемо и на быстрой,
/// и на медвежьей машине, тогда как «проба успела за N миллисекунд» — только на быстрой.
private final class EventOrder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(name)
    }
}
