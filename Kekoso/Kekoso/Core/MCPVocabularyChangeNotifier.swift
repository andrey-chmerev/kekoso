//
//  MCPVocabularyChangeNotifier.swift
//  Kekoso
//

import Foundation

/// Чистое решение о тексте уведомления, которое `MCPLibraryTools.runVocabularyAdd` показывает
/// после того, как агент MCP добавил или обновил правило (REV-8).
///
/// Вынесено из вызывающего тем же приёмом, что `RecordingNoticeLogic`/`CompletionNotifierLogic`
/// рядом: доставка нуждается в `UNUserNotificationCenter`, который в прогоне не подменить, а
/// текст и сам факт «стоит ли вообще уведомлять» — решение, которое обязано проверяться тестами
/// без единого живого уведомления.
nonisolated enum MCPVocabularyChangeNoticeLogic {
    /// Текст уведомления по исходу `vocabulary_add` — называет правило по существу («REV-8:
    /// уведомление должно называть предмет»), а не безликое «словарь изменён»: человек обязан
    /// понять, что именно теперь подменяется, не открывая раздел Vocabulary и не читая журнал
    /// MCP, куда он обычно не заходит.
    ///
    /// `nil` — когда правило не изменилось (`outcome.unchanged > 0`, ни `added`, ни `updated`):
    /// диктовка ведёт себя точно так же, как минуту назад, и уведомлять не о чем (Done: «исход
    /// "ничего не изменилось" уведомления не даёт»).
    ///
    /// Тексты для «добавлено» и «обновлено» различаются намеренно (Done): «добавлено» — совсем
    /// новое правило, «обновлено» — прежнее правило стало подменять текст иначе, и это две
    /// разные новости для человека, который узнаёт о них впервые именно из уведомления, а не
    /// из журнала.
    /// Одно применённое правило и то, чем обернулось его слияние со словарём.
    ///
    /// Структура, а не кортеж из трёх членов: у трёх значений, которые всюду ходят вместе,
    /// есть имя — это применённое правило, — и оно должно стоять в коде, а не подразумеваться.
    struct AppliedRule {
        let word: String
        let replacement: String
        let outcome: VocabularyMergeOutcome
    }

    /// Одно уведомление на всю пачку правил, применённых одним вызовом агента.
    ///
    /// `nil`, если ни одно правило ничего не изменило: «ничего не изменилось» — не новость,
    /// и уведомление о нём было бы шумом (то же правило, что у одиночного текста ниже).
    /// Одно изменённое правило даёт ровно прежний текст — человек, у которого агент правит
    /// словарь по одному правилу, не должен заметить, что внутри что-то стало пакетным.
    static func text(for applied: [AppliedRule]) -> String? {
        let changed = applied.filter { $0.outcome.added > 0 || $0.outcome.updated > 0 }
        guard !changed.isEmpty else { return nil }
        guard changed.count > 1 else {
            let first = changed[0]
            return text(word: first.word, replacement: first.replacement, outcome: first.outcome)
        }

        let addedCount = changed.count { $0.outcome.added > 0 }
        let updatedCount = changed.count - addedCount
        let parts = [
            addedCount > 0 ? Localized.text("added \(addedCount)") : nil,
            updatedCount > 0 ? Localized.text("updated \(updatedCount)") : nil
        ].compactMap { $0 }
        return Localized.text("""
            Agent changed \(changed.count) dictation replacements: \(parts.joined(separator: ", ")).
            """)
    }

    static func text(word: String, replacement: String, outcome: VocabularyMergeOutcome) -> String? {
        let verb: String
        if outcome.added > 0 {
            verb = Localized.text("added")
        } else if outcome.updated > 0 {
            verb = Localized.text("updated")
        } else {
            return nil
        }

        let rule = replacement.isEmpty
            ? Localized.text("\"\(word)\" (term: spelling/casing only, no substitution)")
            : "\"\(word)\" → \"\(replacement)\""
        return Localized.text("Agent \(verb) a dictation replacement: \(rule).")
    }
}

/// Узкая поверхность уведомления о правиле, которое агент MCP изменил в словаре (REV-8) — форма
/// один в один как `RecordingNoticeDelivering` («покажи эту строку, а если разрешения нет —
/// смолчи»), и это не совпадение: разрешение и отправка через `UNUserNotificationCenter`
/// (`RecordingNoticeLogic.shouldDeliver`, AC9) для этого события ничем не отличаются от
/// уведомления записи, поэтому `RecordingNoticeNotifier` реализует оба протокола без единой
/// новой строчки кода отправки — заводить второй класс вокруг того же `UNUserNotificationCenter`
/// значило бы продублировать код, который не отличается по правилам доставки. Отдельный
/// протокол — не отдельная реализация: имя на вызывающей стороне (`MCPLibraryTools`) обязано
/// честно говорить, о каком событии речь, а не занимать протокол, названный в честь записи
/// диктовки, под задачу, к диктовке отношения не имеющую.
///
/// Разница с `CompletionNotifying` — там, где у уведомления есть свои правила (пороги
/// длительности, «одно сводное на пакет»), это отдельный протокол ещё и по контракту вызовов;
/// здесь дополнительных правил нет вовсе, вызывающий уже сам всё решил (`MCPVocabularyChangeNoticeLogic`)
/// и протоколу остаётся только показать готовую строку.
@MainActor
protocol MCPVocabularyChangeNotifying: AnyObject {
    func deliver(_ text: String)
}
