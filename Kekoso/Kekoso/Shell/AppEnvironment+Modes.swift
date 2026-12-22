import Foundation

extension AppEnvironment {
    var dictationRewriter: DictationRewriter {
        DictationRewriter(
            api: translation.api, routerKey: translation.apiKeyStore,
            claudeKey: Self.isSyntheticRun ? MemoryAPIKeyStore() : KeychainAPIKeyStore(account: "claudeCodeAPIKey"),
            catalog: translation.catalog,
            local: OMLXClient(
                key: Self.isSyntheticRun ? MemoryAPIKeyStore() : KeychainAPIKeyStore(account: "omlxAPIKey")
            )
        )
    }

    /// Проверяем доступ в момент выбора в меню. Само раскрытие меню не должно читать Связку ключей.
    func selectDictationMode(_ id: UUID?) {
        if let profile = dictationModes.profiles.first(where: { $0.id == id }),
           let failure = dictationRewriter.configurationFailure(for: profile.provider) {
            recordingNotices?.deliver(failure.localizedDescription)
            return
        }
        dictationModes.activate(id)
    }
}
