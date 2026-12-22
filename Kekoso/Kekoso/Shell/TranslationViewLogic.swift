//
//  TranslationViewLogic.swift
//  Kekoso
//

import Foundation

/// Что показывает пикер модели перевода и какими словами раздел «Перевод» объясняет себя.
///
/// Отдельно от `TranslationView` и `nonisolated` — тем же приёмом, что `LanguagePickerLogic`
/// у пикера языка: список из двух закреплённых пунктов плюс сотен каталожных моделей,
/// отфильтрованный поиском и тумблером «только бесплатные», должен проверяться тестами на
/// голых данных, а не прокруткой поповера руками. Сам каталог (`OpenRouterModel`) и решения
/// о промпте и модели по умолчанию уже живут в `OpenRouterModelCatalogStore` и
/// `TranslationLogic` — этот файл только решает, что из них показать и в каком порядке.
nonisolated enum TranslationViewLogic {
    /// Строка пикера модели: закреплённый пункт (`TranslationLogic.pinnedModels`) либо запись
    /// каталога OpenRouter.
    struct ModelOption: Equatable, Identifiable {
        let id: String
        let title: String
        /// Бесплатна ли модель (`TranslationLogic.isFreeModel`) — красит бейдж строки.
        let isFree: Bool
        /// Закреплённый пункт держится наверху списка и не пропадает из каталога, даже если
        /// в `catalog` пришла запись с тем же `id` (research.md Pitfall 8: `pricing == "0"`
        /// не то же самое, что `:free`, каталожную запись подменять закреплённой нельзя).
        let isPinned: Bool
    }

    /// Строки пикера модели: два закреплённых пункта первыми, затем каталог.
    ///
    /// И закреплённые, и каталожные записи проходят через один и тот же фильтр — «только
    /// бесплатные» и поисковый запрос: без него запрос «deep» на бесплатном тумблере находил
    /// бы «DeepSeek Flash» среди закреплённых пунктов, хотя тумблер её явно просит скрыть.
    /// Пустой каталог и пустой запрос отдают ровно два закреплённых пункта (AC10) — так пикер
    /// остаётся рабочим и без сети.
    static func modelOptions(catalog: [OpenRouterModel], query: String, freeOnly: Bool) -> [ModelOption] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let pinned = TranslationLogic.pinnedModels
            .map { pinned in
                ModelOption(
                    id: pinned.id,
                    title: pinned.title,
                    isFree: TranslationLogic.isFreeModel(pinned.id),
                    isPinned: true
                )
            }
            .filter { option in
                (!freeOnly || option.isFree) && matches(id: option.id, name: option.title, needle: needle)
            }

        let catalogOptions = catalog
            .filter { model in
                let isFree = TranslationLogic.isFreeModel(model.id)
                return (!freeOnly || isFree) && matches(id: model.id, name: model.name, needle: needle)
            }
            .map { model in
                ModelOption(
                    id: model.id,
                    title: model.name,
                    isFree: TranslationLogic.isFreeModel(model.id),
                    isPinned: false
                )
            }

        return pinned + catalogOptions
    }

    /// Подпись под сохранённым `id` модели: у закреплённого пункта — его локализованная
    /// подпись (не «id» из провода), у каталожной модели — человеческое `name`, у id, которого
    /// нет ни там, ни там (каталог не успел загрузиться, ручной ввод, устаревший id) — сам id,
    /// потому что показывать в этом случае пусто или placeholder значило бы скрыть от человека,
    /// что сохранено на самом деле.
    static func title(forModel id: String, catalog: [OpenRouterModel]) -> String {
        if let pinned = TranslationLogic.pinnedModels.first(where: { $0.id == id }) {
            return pinned.title
        }
        if let model = catalog.first(where: { $0.id == id }) {
            return model.name
        }
        return id
    }

    /// Совпадение записи пикера (закреплённой или каталожной) с поисковым запросом —
    /// по `id` и по имени, без учёта регистра. Пустой запрос совпадает всегда: список без
    /// набранного текста показывает всё, что прошло фильтр «только бесплатные».
    private static func matches(id: String, name: String, needle: String) -> Bool {
        guard !needle.isEmpty else { return true }
        return id.lowercased().contains(needle) || name.lowercased().contains(needle)
    }

    /// Присутствие ключа OpenRouter, как его видит раздел «Translation» (REV-25). Отдельный
    /// `.unknown` от `.absent` — Keychain временно недоступен не то же самое, что ключа никогда
    /// не было: баннер «add your key» неуместен для человека, у которого ключ, возможно, есть,
    /// а хранилище просто не ответило с первой попытки.
    nonisolated enum KeyPresence: Equatable {
        case present
        case absent
        case unknown
    }

    /// Подсказка над разделом, когда ключ OpenRouter ещё не задан (R14) — перевод недоступен,
    /// пока в «Integrations» не сохранён проверенный ключ.
    static var noKeyHint: String {
        Localized.text("Add your OpenRouter key in Integrations to translate")
    }

    /// Подсказка над разделом, когда Keychain не ответил на чтение ключа (REV-25) — буквально
    /// та же строка, что и в карточке «Integrations» (`IntegrationsViewLogic.unreadableStoredKeyText`),
    /// а не её копия (CONV-1, раунд 4): причина одна и та же, и два разных текста для неё
    /// выглядели бы как два разных диагноза, а две копии одного текста разошлись бы на первой правке.
    static var keyUnknownHint: String {
        IntegrationsViewLogic.unreadableStoredKeyText
    }

    /// Подсказка под полем ручного ввода id — на случай, если нужной модели ещё нет
    /// в загруженном каталоге (R6: каталог — удобство, не разрешение на выбор).
    static var manualModelHint: String {
        Localized.text("Not in the list? Paste any OpenRouter model id here")
    }

    /// Подпись кнопки возврата промпта к `TranslationLogic.defaultPrompt` (R8).
    static var promptResetTitle: String {
        Localized.text("Reset to default")
    }
}
