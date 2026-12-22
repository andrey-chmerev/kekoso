//
//  MCPViewLogic.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Решения раздела MCP, вынесенные из вьюхи ради теста без живого интерфейса.
///
/// Раздел — витрина над `MCPToolCatalogue` (R21, R23, R29), а не второй источник правды об
/// инструментах: имена, описания и разрушающая пометка приходят из каталога, здесь только их
/// превращение в форму, удобную для списка, и два постоянных текста, которые раздел показывает
/// независимо от состояния переключателя.
nonisolated enum MCPViewLogic {
    /// Одна строка списка инструментов: то немногое, что вьюхе нужно от `MCPTool`, — имя,
    /// описание и разрушающая пометка. Отдельный тип, а не сам `MCPTool` в `ForEach`: `MCPTool`
    /// не `Identifiable`, и раздел не должен решать за каталог, что ещё считать частью строки
    /// (входная схема, `openWorldHint` и прочее — не его дело).
    struct ToolRow: Identifiable, Equatable {
        let id: String
        let description: String
        let isDestructive: Bool
    }

    /// Список инструментов для раздела — тот же порядок, что `MCPToolCatalogue.tools(youTubeAvailable:)`
    /// отдаёт клиенту MCP: раздел обязан показывать ровно то, что агент видит в ответ на
    /// `tools/list`, а не собственное представление о них.
    static func rows(youTubeAvailable: Bool) -> [ToolRow] {
        MCPToolCatalogue.tools(youTubeAvailable: youTubeAvailable).map { tool in
            ToolRow(id: tool.name, description: tool.description, isDestructive: tool.annotations.destructiveHint)
        }
    }

    /// Сколько из показанных инструментов разрушающие — для подписи над списком («N tools,
    /// M destructive»), чтобы число не гадалось по глазам во вьюхе на каждый пересчёт.
    static func destructiveCount(in rows: [ToolRow]) -> Int {
        rows.count { $0.isDestructive }
    }

    /// Пояснение рядом с самим переключателем (R23) — не мелкий disclaimer под ним, а часть
    /// действия: что уходит агенту и что при этом не уходит никуда мимо него. Переключатель
    /// выключен по умолчанию (`AppPreferences.mcpEnabled`), поэтому это первое, что человек
    /// читает, прежде чем решить его включить.
    static var toggleExplanationText: String {
        Localized.text("""
            When on, a connected MCP client — a third-party AI agent — can call the tools below: \
            transcribe files and links, read and edit your vocabulary, and manage installed models. \
            Kekoso itself sends nothing anywhere; only the tool calls and their results are \
            exchanged with that connected agent.
            """)
    }

    /// Пояснение у второго тумблера — доступа к истории, расшифровкам и записям созвонов.
    ///
    /// Называет три вещи, каждая из которых меняет решение: что именно откроется (не «данные», а
    /// продиктованное, расшифровки и стенограммы созвонов), что это чтение (агент не может ни
    /// исправить, ни удалить их через MCP) и зачем это может понадобиться — самый частый
    /// осмысленный сценарий, ради которого тумблер вообще стоит включать.
    static var historyAccessExplanationText: String {
        Localized.text(historyAccessExplanation)
    }

    /// Та же строка ресурсом, до перевода. Отдельной константой, потому что ключ перевода — это
    /// сам английский текст: лишняя запятая в литерале молча оставила бы человека с
    /// непереведённой строкой, и только тест, спрашивающий перевод на явно названном языке
    /// (`Localized.text(_:language:)`), это ловит.
    static let historyAccessExplanation: LocalizedStringResource = """
        Off by default. When on, a connected agent can read what you dictated, the \
        transcripts of files and links you ran through Kekoso, and the transcripts of calls \
        you recorded — for example, to spot words recognition keeps getting wrong and build \
        vocabulary rules from them. Reading only: an agent can’t change or delete any of it. \
        Turn it off and the same tools answer with a refusal.
        """

    /// Постоянная строка о данных внизу раздела (R23) — подпись на месте, не модальное окно и
    /// не всплывающее предупреждение (решение владельца продукта). Живёт здесь одним местом,
    /// а не в самой вьюхе, чтобы `AboutView` могла переиспользовать этот же текст отдельной
    /// задачей вместо того, чтобы переписать его заново.
    static var dataDisclosureText: String {
        Localized.text("""
            Kekoso doesn't send your data anywhere on its own. But once you turn this on, the \
            tools above are used by a separate program — the MCP client — which may reach the \
            network on its own account. What that program does with the results is outside \
            Kekoso's control.
            """)
    }
}
