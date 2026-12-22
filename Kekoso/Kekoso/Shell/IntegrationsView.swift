//
//  IntegrationsView.swift
//  Kekoso
//

import Foundation
import SwiftUI

/// Общие подключения профилей. Ключи и вход CLI не хранятся в самом профиле.
struct IntegrationsView: View {
    /// Транспорт проверки ключа (`GET /key`, R2). По умолчанию — реальный клиент, но конструктор
    /// сеть не трогает: запрос уходит только по нажатию «Verify».
    let api: any OpenRouterAPI
    let connections: ProviderConnections
    let setup: IntegrationSetup?
    let consume: (UUID) -> Void
    @FocusState private var focusRouter: Bool

    /// Хранилище ключа. По умолчанию — `MemoryAPIKeyStore`, не `KeychainAPIKeyStore`: раздел не
    /// должен трогать настоящий Keychain в превью и в местах, где `AppEnvironment` ещё не собран
    /// (тот же довод, что у `mcpEnabledProvider` в `MCPView`).
    let store: any APIKeyStoring

    /// Ключ сохранён или удалён — сигнал вызывающей стороне (`AppEnvironment`) перечитать его
    /// для конвейера перевода. По умолчанию no-op ради превью и тестов.
    let onKeyChanged: () -> Void

    /// Был ли сохранённый ключ отвергнут сервером во время диктовки, не по нажатию «Verify»
    /// (REV-23) — читает `KeyRejectionObservingTranslator.keyRejectedAt` через `AppEnvironment`.
    /// По умолчанию `{ false }` ради превью и тестов без наблюдателя.
    let keyRejected: () -> Bool

    /// Сбрасывает флаг отказа после того, как сохранённый ключ в Keychain действительно
    /// сменился — успешным «Verify» или нажатием «Remove key» (REV-23, REV-43): в обоих
    /// случаях прошлый отказ больше не описывает текущее состояние (ключ либо новый и
    /// подтверждён сетью, либо вовсе удалён). Названо по факту, а не по одному только «Verify»
    /// (`onKeyVerified` раньше не вызывалась при удалении, и флаг отказа переживал «Remove key»
    /// нетронутым). По умолчанию no-op.
    let onStoredKeyChanged: () -> Void

    /// Ключ только что подтверждён сетью и сохранён (REV-57) — человек включил перевод сам, и это
    /// единственный уместный момент спросить разрешение на уведомления: отказы перевода идут
    /// только этим каналом. Отдельно от `onStoredKeyChanged`, который срабатывает и на удаление.
    let onKeyVerified: () -> Void

    /// Что лежит в Keychain для этого ключа (REV-38) — источник истины для строки статуса
    /// и видимости «Remove key». Отдельно от `lastAttempt`: исход одной попытки «Verify»
    /// не должен подменять собой то, что физически сохранено в хранилище.
    @State private var storedKey: IntegrationsViewLogic.StoredKeyStatus

    /// Исход последней попытки «Verify» (REV-38) — баннер над полем, не статус хранилища.
    /// `nil` — ни одной попытки в этом сеансе ещё не было, либо она не оставляет баннера
    /// (`.accepted`).
    @State private var lastAttempt: IntegrationsViewLogic.VerificationOutcome?

    @State private var keyInput = ""
    @State private var isVerifying = false
    @State private var removeErrorText: String?

    /// Токен поколения операции (REV-2): «Remove key» инкрементирует его синхронно перед
    /// удалением. `performVerify` запоминает поколение на старте и сверяет его с текущим,
    /// когда сеть уже ответила — если оно сменилось, значит между стартом и ответом произошло
    /// удаление, и результат проверки отбрасывается, а не воскрешает удалённый ключ.
    @State private var operationGeneration = 0

    init(
        api: any OpenRouterAPI = URLSessionOpenRouterAPI(),
        connections: ProviderConnections = .preview,
        setup: IntegrationSetup? = nil, consume: @escaping (UUID) -> Void = { _ in },
        store: any APIKeyStoring = MemoryAPIKeyStore(),
        onKeyChanged: @escaping () -> Void = {},
        keyRejected: @escaping () -> Bool = { false },
        onStoredKeyChanged: @escaping () -> Void = {},
        onKeyVerified: @escaping () -> Void = {}
    ) {
        self.api = api
        self.connections = connections
        self.setup = setup
        self.consume = consume
        self.store = store
        self.onKeyChanged = onKeyChanged
        self.keyRejected = keyRejected
        self.onStoredKeyChanged = onStoredKeyChanged
        self.onKeyVerified = onKeyVerified
        // Читается здесь, а не в `.task`: тот выполняется после первого кадра, и раздел успевал
        // бы мигнуть «not set» человеку, у которого ключ уже лежит в Keychain с прошлого раза —
        // тот же довод, что у `MCPView.init`.
        _storedKey = State(initialValue: IntegrationsViewLogic.initialStatus(store: store, keyRejected: keyRejected))
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Integrations")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(KekosoTheme.textPrimary)

                    VStack(spacing: 12) {
                        connection(.codex)
                        connection(.claude)
                        openRouterCard.id(RewriteProvider.openRouter)
                        connection(.omlx)
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: setup?.id) {
                guard let setup else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                reader.scrollTo(setup.provider, anchor: .center)
                focusRouter = setup.provider == .openRouter && setup.action == .manageKey
                consume(setup.id)
            }
        }
    }

    private func connection(_ provider: RewriteProvider) -> some View {
        ProviderConnectionView(provider: provider, connections: connections,
                               setup: setup?.provider == provider ? setup : nil)
            .id(provider)
    }

    private var openRouterCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("OpenRouter").font(.headline)
                Spacer()
                statusRow
            }
            HStack {
                SecureField("sk-or-v1-…", text: $keyInput)
                    .accessibilityLabel("OpenRouter API key")
                    .focused($focusRouter)
                    .disableAutocorrection(true)
                    .disabled(isVerifying)
                    .onSubmit { Task { await performVerify() } }
                Button(isVerifying ? "Verifying…" : "Verify") { Task { await performVerify() } }
                    .disabled(!canVerify)
                if IntegrationsView.hasStoredKey(storedKey) {
                    Button("Remove key", role: .destructive) { performRemove() }
                        .disabled(isVerifying)
                }
            }
            attemptBanner

            if let removeErrorText {
                Text(removeErrorText)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            disclosureFooter
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    /// Строка статуса — только про то, что лежит в Keychain (`storedKey`, REV-38). Исход
    /// последней попытки «Verify» рисует отдельный `attemptBanner`, а не эта строка: черновик,
    /// который сервер отверг, не должен подменять собой «Verified» уже сохранённого ключа.
    @ViewBuilder
    private var statusRow: some View {
        switch storedKey {
        case .notSet:
            Text("No API key").font(.callout).foregroundStyle(KekosoTheme.textSecondary)
        case .rejectedDuringDictation:
            Text(IntegrationsViewLogic.rejectedDuringDictationText)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.danger)
        case .unreadable:
            Text(IntegrationsViewLogic.unreadableStoredKeyText)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.danger)
        case .verified(let quota):
            VStack(alignment: .leading, spacing: 4) {
                if let quota {
                    Label("Verified", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(KekosoTheme.success)
                    Text(IntegrationsViewLogic.quotaText(quota))
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("API key saved in Keychain").font(.callout).foregroundStyle(KekosoTheme.textSecondary)
                }
            }
        }
    }

    /// Баннер попытки «Verify» (REV-38) — рядом со строкой статуса, но независим от неё:
    /// «ключ отвергнут» о черновике не означает, что сохранённый ключ (если он есть) перестал
    /// быть `.verified` в строке выше.
    @ViewBuilder
    private var attemptBanner: some View {
        if let lastAttempt, let text = IntegrationsViewLogic.attemptBannerText(lastAttempt) {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.danger)
        }
    }

    /// Постоянная строка о данных (R4) — подпись на месте плюс ссылка на политику приватности
    /// OpenRouter, тем же приёмом, что `MCPView.disclosureFooter`.
    private var disclosureFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(IntegrationsViewLogic.dataDisclosureText)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            if let url = IntegrationsViewLogic.privacyPolicyURL {
                Link("Read the OpenRouter privacy policy", destination: url)
                    .font(.system(size: 11))
            }
        }
    }

    private var canVerify: Bool {
        !isVerifying && (!IntegrationsViewLogic.normalizeKey(keyInput).isEmpty || Self.hasStoredKey(storedKey))
    }

    /// «Remove key» имеет смысл, только если в хранилище что-то лежит (REV-38) — решается
    /// исключительно `storedKey`, а не исходом последней попытки: отвергнутый черновик
    /// (`lastAttempt == .rejected`) не значит, что убирать нечего — сохранённый рабочий ключ
    /// как лежал в Keychain, так и лежит.
    private static func hasStoredKey(_ status: IntegrationsViewLogic.StoredKeyStatus) -> Bool {
        status != .notSet
    }

    private func performVerify() async {
        guard canVerify else { return }
        isVerifying = true
        // Поколение операции запоминается ДО `await`, чтобы после ответа сети сравнить его
        // с текущим — если «Remove key» успел отработать за это время, `shouldApply` вернёт
        // `false`, и результат ниже не тронет ни `status`, ни Keychain (REV-2).
        let startedGeneration = operationGeneration
        let checkingSaved = IntegrationsViewLogic.normalizeKey(keyInput).isEmpty
        let rawKey: String
        if checkingSaved {
            guard case .present(let saved) = store.readState() else {
                storedKey = IntegrationsViewLogic.initialStatus(store: store, keyRejected: keyRejected)
                isVerifying = false
                return
            }
            rawKey = saved
        } else {
            rawKey = keyInput
        }
        let outcome = await IntegrationsViewLogic.verify(rawKey: rawKey, api: api)
        isVerifying = false
        let currentGeneration = operationGeneration
        let shouldApply = IntegrationsViewLogic.shouldApply(
            startedGeneration: startedGeneration,
            currentGeneration: currentGeneration
        )
        guard shouldApply else {
            return
        }
        // `commit` пишет в Keychain только на `.accepted`; `.rejected`/`.offline` возвращаются
        // насквозь, а неудачная запись превращается в `.storeWriteFailed` (REV-38) — ни один
        // из них сам по себе не решает, что теперь лежит в хранилище.
        let finalOutcome = checkingSaved ? outcome :
            IntegrationsViewLogic.commit(outcome: outcome, rawKey: rawKey, store: store)
        storedKey = IntegrationsViewLogic.apply(outcome: finalOutcome, to: storedKey)
        if checkingSaved, case .rejected = finalOutcome { storedKey = .rejectedDuringDictation }
        lastAttempt = checkingSaved && finalOutcome == .rejected ? nil : finalOutcome
        removeErrorText = nil
        if case .accepted = finalOutcome {
            // Отказ ключа, зафиксированный во время диктовки (REV-23), больше не описывает
            // текущее состояние — человек только что подтвердил ключ сетью.
            onStoredKeyChanged()
            onKeyVerified()
            // Успешно сохранённый ключ не остаётся в открытом виде в поле, но только если
            // человек не успел набрать поверх него новый (REV-26).
            if IntegrationsViewLogic.shouldClearInput(keyInput: keyInput, verifiedRawKey: rawKey) {
                keyInput = ""
            }
        }
        onKeyChanged()
    }

    /// `try?` здесь недопустим (см. правило проекта про Keychain-статус): неудачное удаление
    /// обязано остаться видимым человеку, а не молча вернуть раздел в состояние «ключа нет»,
    /// пока запись всё ещё лежит в Keychain.
    private func performRemove() {
        // Инкремент до самого удаления и синхронно (не в `Task`) — `performVerify`, летящий
        // в этот момент над сетью, обязан увидеть смену поколения при первой же проверке
        // после `await`, а не в состоянии гонки с этим присваиванием (REV-2).
        operationGeneration += 1
        do {
            try store.delete()
            storedKey = .notSet
            // Баннер попытки описывал ключ, которого теперь нет — оставлять его после
            // «Remove key» означало бы указывать на несуществующее состояние.
            lastAttempt = nil
            keyInput = ""
            removeErrorText = nil
            // REV-43: удаление тоже обязано сбросить флаг отказа, зафиксированный во время
            // диктовки — раньше это делал только успешный «Verify», и `keyRejectedAt` переживал
            // «Remove key» нетронутым, хотя ключа, который был отвергнут, больше нет.
            onStoredKeyChanged()
            onKeyChanged()
        } catch {
            removeErrorText = IntegrationsViewLogic.removeFailedText
        }
    }
}

/// Фейк `OpenRouterAPI` только для превью — отдаёт постоянную квоту без обращения к сети,
/// чтобы канва показывала карточку в состоянии «Verified» без реального ключа.
private nonisolated struct PreviewVerifiedOpenRouterAPI: OpenRouterAPI {
    func keyInfo(apiKey: String) async throws -> OpenRouterKeyInfo {
        let json = """
        {"data":{"is_free_tier":true,"limit":10,"usage":0,\
        "free_model_daily_requests":{"remaining":38,"limit":50}}}
        """
        return try JSONDecoder().decode(OpenRouterKeyInfo.self, from: Data(json.utf8))
    }

    func models(apiKey: String?) async throws -> [OpenRouterModel] {
        []
    }

    func chatCompletion(_ body: OpenRouterChatRequest, apiKey: String) async throws -> OpenRouterChatResponse {
        throw URLError(.badServerResponse)
    }
}

#Preview("Integrations — no key") {
    IntegrationsView(api: PreviewVerifiedOpenRouterAPI(), store: MemoryAPIKeyStore())
        .frame(width: 640, height: 420)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}

#Preview("Integrations — verified") {
    IntegrationsView(api: PreviewVerifiedOpenRouterAPI(), store: MemoryAPIKeyStore(storedKey: "sk-or-v1-preview"))
        .frame(width: 640, height: 420)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
