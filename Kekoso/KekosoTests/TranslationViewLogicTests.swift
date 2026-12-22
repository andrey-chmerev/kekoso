//
//  TranslationViewLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

@Suite("Раздел Translation: модели и языки (TranslationViewLogic)")
struct TranslationViewLogicTests {
    /// Название содержит «deep», id — нет: ловит фильтр, который ищет только по `id`.
    private let modelMatchingByName = OpenRouterModel(
        id: "openai/gpt-5-mini",
        name: "Deep Research Mini",
        pricing: nil,
        supportedParameters: nil
    )

    /// Id содержит «deep», название — нет: ловит фильтр, который ищет только по имени.
    private let modelMatchingByID = OpenRouterModel(
        id: "vendor/deepwave-7b:free",
        name: "Wave 7B",
        pricing: nil,
        supportedParameters: nil
    )

    /// Бесплатная каталожная модель без «deep» ни в имени, ни в id — контроль фильтра
    /// «только бесплатные» независимо от поиска.
    private let freeUnrelatedModel = OpenRouterModel(
        id: "meta/llama-5:free",
        name: "Llama 5",
        pricing: nil,
        supportedParameters: nil
    )

    /// Платная модель без «deep» — не должна проходить ни поиск «deep», ни тумблер «только
    /// бесплатные».
    private let paidUnrelatedModel = OpenRouterModel(
        id: "anthropic/claude-4",
        name: "Claude 4",
        pricing: nil,
        supportedParameters: nil
    )

    // MARK: - modelOptions

    @Test("пустой каталог отдаёт ровно два закреплённых пункта (AC10)")
    func emptyCatalogGivesExactlyTwoPinnedOptions() {
        let options = TranslationViewLogic.modelOptions(catalog: [], query: "", freeOnly: false)

        #expect(options.count == 2)
        #expect(options[0].id == TranslationLogic.defaultModel)
        #expect(options[0].isPinned)
        #expect(options[1].id == TranslationLogic.recommendedFastModel)
        #expect(options[1].isPinned)
    }

    @Test("«только бесплатные» прячет DeepSeek Flash, оставляет openrouter/free и :free-модели")
    func freeOnlyHidesPaidPinnedButKeepsFreeEntries() {
        let options = TranslationViewLogic.modelOptions(
            catalog: [freeUnrelatedModel, paidUnrelatedModel],
            query: "",
            freeOnly: true
        )
        let ids = Set(options.map(\.id))

        #expect(ids.contains(TranslationLogic.defaultModel))
        #expect(!ids.contains(TranslationLogic.recommendedFastModel))
        #expect(ids.contains(freeUnrelatedModel.id))
        #expect(!ids.contains(paidUnrelatedModel.id))
        #expect(options.allSatisfy { $0.isFree })
    }

    @Test("поиск «deep» находит и по имени, и по id каталожной модели")
    func searchFindsByNameAndByID() {
        let options = TranslationViewLogic.modelOptions(
            catalog: [modelMatchingByName, modelMatchingByID, paidUnrelatedModel],
            query: "deep",
            freeOnly: false
        )
        let ids = Set(options.map(\.id))

        #expect(ids.contains(modelMatchingByName.id))
        #expect(ids.contains(modelMatchingByID.id))
        #expect(!ids.contains(paidUnrelatedModel.id))
    }

    @Test("поиск не зависит от регистра и лишних пробелов")
    func searchIgnoresCaseAndWhitespace() {
        let options = TranslationViewLogic.modelOptions(
            catalog: [modelMatchingByName, paidUnrelatedModel],
            query: "  DEEP  ",
            freeOnly: false
        )

        #expect(options.map(\.id).contains(modelMatchingByName.id))
        #expect(!options.map(\.id).contains(paidUnrelatedModel.id))
    }

    @Test("закреплённые пункты идут первыми при любом запросе, если совпадают")
    func pinnedEntriesComeFirstWhenTheyMatchTheQuery() {
        let options = TranslationViewLogic.modelOptions(
            catalog: [modelMatchingByName],
            query: "deep",
            freeOnly: false
        )

        // «Free (OpenRouter picks a free model)» не содержит «deep» и выпадает из списка;
        // остаётся один закреплённый пункт — DeepSeek Flash, — и он обязан стоять перед
        // каталожной моделью, а не после неё.
        #expect(options.first?.id == TranslationLogic.recommendedFastModel)
        #expect(options.first?.isPinned == true)
        #expect(options.last?.id == modelMatchingByName.id)
    }

    @Test("закреплённый пункт, не совпавший с запросом, из списка выпадает")
    func nonMatchingPinnedEntryIsExcluded() {
        let options = TranslationViewLogic.modelOptions(catalog: [], query: "deep", freeOnly: false)

        #expect(options.count == 1)
        #expect(options.first?.id == TranslationLogic.recommendedFastModel)
    }

    // MARK: - title(forModel:catalog:)

    @Test("подпись закреплённого id — его локализованный текст, а не сам id")
    func pinnedModelTitleUsesLocalizedLabel() {
        let expected = TranslationLogic.pinnedModels.first { $0.id == TranslationLogic.defaultModel }?.title

        #expect(TranslationViewLogic.title(forModel: TranslationLogic.defaultModel, catalog: []) == expected)
    }

    @Test("подпись каталожного id — человеческое имя модели")
    func catalogModelTitleUsesModelName() {
        let title = TranslationViewLogic.title(forModel: modelMatchingByName.id, catalog: [modelMatchingByName])

        #expect(title == modelMatchingByName.name)
    }

    @Test("подпись неизвестного id — сам id, а не пустая строка или placeholder")
    func unknownModelTitleFallsBackToTheIDItself() {
        let title = TranslationViewLogic.title(forModel: "vendor/unknown-model", catalog: [])

        #expect(title == "vendor/unknown-model")
    }

    // MARK: - Подсказки

    @Test("подсказки раздела несут свой смысл: куда идти за ключом, что id можно вписать, что промпт сбрасывается")
    func hintsCarryTheirMeaning() {
        // TEST-2 (раунд 4): «не пусто» пропускало бы перепутанные строки — проверяется смысл.
        #expect(TranslationViewLogic.noKeyHint.contains("Integrations"))
        #expect(TranslationViewLogic.manualModelHint.contains("model id"))
        #expect(TranslationViewLogic.promptResetTitle.contains("default"))
    }

    @Test("подсказка о нечитаемом ключе — та же строка, что в карточке Integrations (CONV-1)")
    func keyUnknownHintIsTheIntegrationsText() {
        #expect(TranslationViewLogic.keyUnknownHint == IntegrationsViewLogic.unreadableStoredKeyText)
        #expect(TranslationViewLogic.keyUnknownHint.contains("Keychain"))
    }

    // MARK: - KeyPresence (REV-25)

    @Test("подсказка «Keychain не отвечает» отличается от «ключа нет»")
    func keyUnknownHintDiffersFromNoKeyHint() {
        #expect(TranslationViewLogic.keyUnknownHint != TranslationViewLogic.noKeyHint)
    }

    @Test("подсказка «Keychain не отвечает» называет Keychain, а не OpenRouter")
    func keyUnknownHintMentionsKeychain() {
        #expect(TranslationViewLogic.keyUnknownHint.contains("Keychain"))
    }
}
