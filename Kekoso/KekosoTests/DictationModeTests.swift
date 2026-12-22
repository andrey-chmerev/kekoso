import Foundation
import Testing
@testable import Kekoso

@MainActor
@Suite("Профили диктовки")
struct DictationModeTests {
    private struct FakeEditor: DictationRewriting {
        var fails = false
        func rewrite(_ text: String, mode: DictationMode) async throws -> String {
            if fails { throw RewriteFailure.unavailable }
            return mode.model + " / " + text
        }
    }

    @Test("Активация сохраняется, смена провайдера и удаление выключают обработку")
    func preferences() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = DictationModes(defaults: defaults)
        #expect(modes.active == nil)
        var profile = try #require(modes.profiles.first)
        modes.activate(profile.id)
        #expect(modes.active == nil)
        profile.model = "local"
        modes.save(profile)
        modes.activate(profile.id)
        #expect(DictationModes(defaults: defaults).active == profile)
        profile.provider = .codex
        modes.save(profile)
        #expect(modes.active == nil)
        modes.activate(profile.id)
        modes.remove(profile.id)
        #expect(DictationModes(defaults: defaults).active == nil)
    }

    @Test("Свой профиль, смена задачи, изменение модели и выключение переживают перезапуск")
    func customProfile() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = DictationModes(defaults: defaults)
        #expect(modes.profiles.count == 7)
        var basic = try #require(modes.profiles.first)
        basic.model = "first"
        modes.save(basic)
        modes.activate(basic.id)
        var custom = DictationMode(name: "Свой профиль", prompt: "В виде списка")
        custom.provider = .openRouter
        custom.model = "second"
        modes.save(custom)
        #expect(modes.active == basic)
        modes.activate(custom.id)
        #expect(DictationModes(defaults: defaults).active == custom)
        custom.model = "third"
        modes.save(custom)
        #expect(modes.active == nil)
        modes.activate(basic.id)
        #expect(modes.active == basic)
        modes.activate(nil)
        #expect(DictationModes(defaults: defaults).active == nil)
    }

    private struct WaitingEditor: DictationRewriting {
        let started: AsyncStream<Void>.Continuation
        func rewrite(_ text: String, mode: DictationMode) async throws -> String {
            started.yield()
            try await Task.sleep(for: .seconds(2))
            return text
        }
    }

    @Test("Отмена во время обработки не вставляет текст и не создаёт запись в истории",
          .timeLimit(.minutes(1)))
    func cancelled() async {
        let rig = Rig()
        let (events, started) = AsyncStream<Void>.makeStream()
        rig.coordinator.makeRewriteSession = { _, _ in
            RewriteSession(mode: DictationMode(name: "Тест", prompt: "Правка"),
                           rewriter: WaitingEditor(started: started))
        }
        rig.engine.transcriptToReturn = Transcript(text: "текст")
        await rig.coordinator.beginRecording()
        let work = Task { await rig.coordinator.finishRecording() }
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        rig.coordinator.cancelRecording()
        await work.value
        #expect(rig.history.appended.isEmpty)
        #expect(rig.delivery.deliveredText == nil)
        #expect(rig.announcements.isEmpty)
        #expect(rig.panel.progress == [.transcribing, .editing])
    }

    @Test("Профиль фиксируется при нажатии, оригинал остаётся в истории")
    func snapshot() async throws {
        let rig = Rig()
        var profile = DictationMode(name: "Тест", prompt: "Правка")
        profile.model = "first"
        profile.effort = "high"
        rig.coordinator.makeRewriteSession = { _, _ in RewriteSession(mode: profile, rewriter: FakeEditor()) }
        rig.engine.transcriptToReturn = Transcript(text: "  раз   два  ")
        await rig.coordinator.beginRecording()
        #expect(rig.panel.profile == DictationProfileLabel(mode: profile))
        profile.model = "second"
        await rig.coordinator.finishRecording()
        let record = try #require(rig.history.appended.first)
        let trace = try #require(record.rewrite)
        #expect(trace.profile == "Тест")
        #expect(trace.model == "first")
        #expect(trace.effort == "high")
        #expect(trace.seconds >= 0)
        #expect(trace.succeeded)
        #expect(rig.panel.progress == [.transcribing, .editing, .pasting, .finished(pasted: true, rewrite: trace)])
        #expect(record.originalText == "раз два")
        #expect(record.text == "first / раз два")
        #expect(record.translation == nil)
        #expect(rig.delivery.deliveredText == record.text)
    }

    @Test("При отказе модели оригинал доставляется один раз")
    func fallback() async {
        let rig = Rig()
        rig.coordinator.makeRewriteSession = { _, _ in
            RewriteSession(mode: DictationMode(name: "Тест", prompt: "Правка"), rewriter: FakeEditor(fails: true))
        }
        rig.engine.transcriptToReturn = Transcript(text: "привет")
        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()
        #expect(rig.history.appended.count == 1)
        #expect(rig.delivery.deliveredText == "привет")
        #expect(rig.announcements.count == 1)
        let trace = rig.history.appended.first?.rewrite
        #expect(trace?.succeeded == false)
        #expect(rig.panel.progress.last == .finished(pasted: true, rewrite: trace))
    }

    @Test("Перевод и пробная запись не открывают сессию постобработки")
    func isolatedActions() {
        let rig = Rig()
        rig.coordinator.makeRewriteSession = { _, _ in Issue.record("Лишний вызов"); return nil }
        _ = rig.coordinator.openSession(action: .translateDictation)
        rig.coordinator.cancelRecording()
        rig.coordinator.trialSink = { _ in }
        _ = rig.coordinator.openSession(action: .toggleRecording)
        rig.coordinator.cancelRecording()
    }

    @Test("Каталог oMLX берёт только языковые модели с этого Mac")
    func localOnly() async throws {
        let local = OMLXClient(key: MemoryAPIKeyStore()) { request in
            #expect(request.url?.absoluteString == "http://127.0.0.1:8000/v1/models")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return (Data("""
            {"data":[{"id":"one","model_type":"llm"},{"id":"two","model_type":"vlm"},
            {"id":"vec","model_type":"embedding"},{"id":"tts","model_type":"audio_tts"}]}
            """.utf8), 200)
        }
        #expect(try await local.models() == ["one", "two"])
    }

    @Test("oMLX получает выбранную модель и ключ отдельно от инструкции и текста")
    func localChat() async throws {
        let local = OMLXClient(key: MemoryAPIKeyStore(storedKey: "test")) { request in
            #expect(request.url?.absoluteString == "http://127.0.0.1:8000/v1/chat/completions")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
            let data = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["model"] as? String == "one")
            #expect(json["stream"] as? Bool == false)
            #expect(json["chat_template_kwargs"] as? [String: Bool] == ["enable_thinking": false])
            let messages = try #require(json["messages"] as? [[String: String]])
            #expect(messages.first?["content"]?.hasSuffix("Правка") == true)
            #expect(messages.last == ["role": "user", "content": "привет"])
            return (Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"Привет!"}}]}"#.utf8), 200)
        }
        var mode = DictationMode(name: "Тест", prompt: "Правка")
        mode.model = "one"
        #expect(mode.provider == .omlx)
        #expect(try await local.rewrite("привет", mode: mode) == "Привет!")
    }

    @Test("Отказ авторизации, редирект и обрезанный ответ oMLX приводят к отказу без отправки в облако",
          arguments: [401, 302, 200])
    func rejected(status: Int) async throws {
        let local = OMLXClient(key: MemoryAPIKeyStore()) { _ in
            (Data(#"{"choices":[{"finish_reason":"length","message":{"content":"обрыв"}}]}"#.utf8), status)
        }
        var mode = DictationMode(name: "Тест", prompt: "Правка")
        mode.model = "one"
        let service = DictationRewriter(api: nil, routerKey: MemoryAPIKeyStore(), claudeKey: MemoryAPIKeyStore(),
                                        catalog: nil, local: local)
        let expected: RewriteFailure = status == 401 ? .missingKey : status == 302 ? .localModel : .invalidResult
        await #expect(throws: expected) { try await service.rewrite("текст", mode: mode) }
    }

    private nonisolated struct Router: OpenRouterAPI {
        func keyInfo(apiKey: String) async throws -> OpenRouterKeyInfo { throw RewriteFailure.unavailable }
        func models(apiKey: String?) async throws -> [OpenRouterModel] { throw RewriteFailure.unavailable }
        func chatCompletion(_ body: OpenRouterChatRequest, apiKey: String) async throws -> OpenRouterChatResponse {
            #expect(apiKey == "router")
            #expect(body.model == "selected")
            #expect(body.reasoning.effort == "high")
            #expect(body.reasoning.enabled == nil)
            #expect(body.reasoning.exclude)
            #expect(body.messages.last?.content == "фраза")
            #expect(body.provider.dataCollection == "deny")
            let data = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":" Фраза. "}}]}"#.utf8)
            return try JSONDecoder().decode(OpenRouterChatResponse.self, from: data)
        }
    }

    @Test("OpenRouter использует свой ключ и выбранную в профиле модель")
    func viaRouter() async throws {
        var mode = DictationMode(name: "Тест", prompt: "Правка")
        mode.provider = .openRouter
        mode.model = "selected"
        mode.effort = "high"
        let local = OMLXClient(key: MemoryAPIKeyStore()) { _ in
            Issue.record("Лишний вызов oMLX")
            throw RewriteFailure.unavailable
        }
        let service = DictationRewriter(api: Router(), routerKey: MemoryAPIKeyStore(storedKey: "router"),
                                        claudeKey: MemoryAPIKeyStore(), catalog: nil, local: local)
        #expect(service.configurationFailure(for: .openRouter) == nil)
        #expect(try await service.rewrite("фраза", mode: mode) == "Фраза.")
        try service.routerKey.delete()
        #expect(service.configurationFailure(for: .openRouter) == .missingKey)
        #expect(service.configurationFailure(for: .omlx) == nil)
        await #expect(throws: RewriteFailure.missingKey) { try await service.rewrite("фраза", mode: mode) }
    }

    @Test("CLI не получает диктовку через аргументы и не вставляет служебный вывод")
    func cli() throws {
        var mode = DictationMode(name: "Тест", prompt: "Секрет")
        mode.provider = .codex
        mode.model = "--help"
        #expect(!mode.isReady)
        mode.model = "example"
        let args = RewriteCLI.arguments(mode)
        #expect(args.contains("example"))
        #expect(!args.contains { $0.contains("model_reasoning_effort") })
        #expect(mode.effortLevels(codex: ["example": ["high", "ultra"]]) == ["high", "ultra"])
        mode.effort = "high"
        #expect(RewriteCLI.arguments(mode).suffix(3) == ["-c", "model_reasoning_effort=\"high\"", "-"])
        #expect(!args.contains(mode.prompt))
        #expect(args.contains("--ignore-user-config"))
        let data = Data("""
        {"type":"item.completed","item":{"type":"agent_message","text":"Готово"}}
        """.utf8)
        #expect(throws: RewriteFailure.self) { try RewriteCLI.output(data, provider: .codex) }
        let done = data + Data("\n{\"type\":\"turn.completed\"}".utf8)
        #expect(try RewriteCLI.output(done, provider: .codex) == "Готово")
        let claude = Data(#"{"subtype":"success","is_error":false,"result":"Текст"}"#.utf8)
        #expect(try RewriteCLI.output(claude, provider: .claude) == "Текст")
        mode.provider = .claude
        let account = RewriteCLI.arguments(mode)
        #expect(!account.contains("--bare"))
        #expect(account.contains("--safe-mode"))
        #expect(account.contains("--strict-mcp-config"))
        #expect(account.contains("--no-session-persistence"))
        #expect(account.contains("--disable-slash-commands"))
        #expect(account.drop(while: { $0 != "--tools" }).prefix(2) == ["--tools", ""])
        #expect(RewriteCLI.arguments(mode, usingAPIKey: true).contains("--bare"))
        #expect(RewriteCLI.arguments(mode).suffix(2) == ["--effort", "high"])
    }

    @Test("Выбранный уровень передаётся в тело запроса без обращения к серверу")
    func effortBody() async throws {
        let local = OMLXClient(key: MemoryAPIKeyStore()) { request in
            let data = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["reasoning_effort"] as? String == "medium")
            #expect(json["chat_template_kwargs"] as? [String: Bool] == ["enable_thinking": true])
            return (Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"Привет!"}}]}"#.utf8), 200)
        }
        var mode = DictationMode(name: "Тест", prompt: "Правка")
        mode.model = "test"
        mode.effort = "medium"
        #expect(try await local.rewrite("привет", mode: mode) == "Привет!")
    }
}

@Suite("Подключения провайдеров")
struct ProviderConnectionTests {
    @Test("Вход и проверка статуса используют собственные команды каждого CLI")
    func arguments() {
        #expect(RewriteCLI.accountArguments(.codex, login: true) == ["login"])
        #expect(RewriteCLI.accountArguments(.codex, login: false) == ["login", "status"])
        #expect(RewriteCLI.accountArguments(.claude, login: true).suffix(2) == ["auth", "login"])
        #expect(RewriteCLI.accountArguments(.claude, login: false).suffix(2) == ["auth", "status"])
        #expect(RewriteCLI.accountArguments(.omlx, login: false).isEmpty)
        #expect(RewriteCLI.accountArguments(.openRouter, login: true).isEmpty)
    }

    @Test("Без ключа Claude доступен вход CLI, при сбое Связки ключей способ оплаты не меняется")
    func credentials() async throws {
        let local = OMLXClient(key: MemoryAPIKeyStore())
        let client = DictationRewriter(api: nil, routerKey: MemoryAPIKeyStore(), claudeKey: MemoryAPIKeyStore(),
                                       catalog: nil, local: local)
        let failure = client.configurationFailure(for: .claude)
        #expect(failure == nil || failure == .missingCLI)
        var profile = DictationMode(name: "Тест", prompt: "Тест")
        profile.provider = .claude
        let broken = DictationRewriter(api: nil, routerKey: MemoryAPIKeyStore(), claudeKey: ThrowingAPIKeyStore(),
                                      catalog: nil, local: local)
        await #expect(throws: ThrowingAPIKeyStore.ReadFailure.self) {
            try await broken.rewrite("Тест", mode: profile)
        }
    }

    @Test("Проверка ключа отделена от входа, отклонённый ключ не заменяет рабочий")
    func keys() async throws {
        let connections = ProviderConnections(
            claudeKey: MemoryAPIKeyStore(storedKey: "old"), localKey: MemoryAPIKeyStore(),
            account: { _, _ in Issue.record("Лишний вход CLI"); return false },
            checkKey: { provider, key in
                if key == "wrong" { throw RewriteFailure.missingKey }
                if provider == .claude { #expect(key == "valid") }
                if provider == .omlx { #expect(key == nil || key == "local") }
            }
        )
        await #expect(throws: RewriteFailure.missingKey) {
            try await connections.verify(.claude, draft: "wrong")
        }
        #expect(try connections.claudeKey.read() == "old")
        try await connections.verify(.claude, draft: " valid ")
        try await connections.verify(.claude, draft: "")
        try await connections.verify(.omlx, draft: "")
        #expect(try connections.localKey.read() == nil)
        try await connections.verify(.omlx, draft: "local")
        #expect(try connections.claudeKey.read() == "valid")
        #expect(try connections.localKey.read() == "local")
        try connections.claudeKey.delete()
        await #expect(throws: RewriteFailure.missingKey) {
            try await connections.verify(.claude, draft: "")
        }
        #expect(try connections.localKey.read() == "local")
    }
}
