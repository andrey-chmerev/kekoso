//
//  MCPTool.swift
//  KekosoMCPKit
//

import Foundation

/// Подсказки клиенту о поведении инструмента — `readOnlyHint`, `destructiveHint`,
/// `idempotentHint`, `openWorldHint` из `schema/2026-07-28/schema.ts`.
///
/// Умолчания здесь — это буква спецификации, а не выбор Swift: `destructiveHint` и
/// `openWorldHint` по умолчанию `true`, `readOnlyHint` и `idempotentHint` — `false`.
/// Инструмент, который забыл объявить аннотацию явно, обязан выглядеть как разрушающий
/// и работающий с внешним миром, а не наоборот — ошибка в эту сторону безопасна (клиент
/// на всякий случай переспросит пользователя), ошибка в обратную (тихо посчитать неизвестный
/// инструмент безопасным) — нет.
///
/// Важно и для читателя этого типа, и для того, кто спроектирует клиент поверх него:
/// по тексту спецификации аннотации — это **недоверенная подсказка**, а не механизм контроля
/// доступа. Инструмент может объявить `readOnlyHint: true` и всё равно писать на диск — клиент
/// обязан считать это ложью до подтверждения, и ничего в этом типе не должно давать повод
/// строить проверку прав на основе одних этих полей.
public nonisolated struct MCPToolAnnotations: Sendable, Hashable, Codable {
    public var readOnlyHint: Bool
    public var destructiveHint: Bool
    public var idempotentHint: Bool
    public var openWorldHint: Bool

    public init(
        readOnlyHint: Bool = false,
        destructiveHint: Bool = true,
        idempotentHint: Bool = false,
        openWorldHint: Bool = true
    ) {
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
        self.idempotentHint = idempotentHint
        self.openWorldHint = openWorldHint
    }
}

/// Один инструмент из каталога, который `kekoso-mcp` отдаёт клиенту в ответ на `tools/list`.
///
/// `requiresUserInteraction` не ложится рядом с `annotations` в корень объекта: это не поле
/// стандарта MCP, а расширение Anthropic (`_meta["anthropic/requiresUserInteraction"]`) —
/// смешать его с полями спецификации значило бы выдать частное расширение за часть протокола
/// перед клиентом, который спецификацию проверяет строго.
public nonisolated struct MCPTool: Sendable {
    public let name: String
    public let description: String
    public let inputSchema: MCPSchema
    public let outputSchema: MCPSchema?
    public let annotations: MCPToolAnnotations
    public let requiresUserInteraction: Bool

    public init(
        name: String,
        description: String,
        inputSchema: MCPSchema,
        outputSchema: MCPSchema? = nil,
        annotations: MCPToolAnnotations = MCPToolAnnotations(),
        requiresUserInteraction: Bool = false
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.annotations = annotations
        self.requiresUserInteraction = requiresUserInteraction
    }
}

// MARK: - Codable

extension MCPTool: Codable {
    private enum CodingKeys: String, CodingKey {
        case name, description, inputSchema, outputSchema, annotations
        case meta = "_meta"
    }

    private enum MetaKeys: String, CodingKey {
        case requiresUserInteraction = "anthropic/requiresUserInteraction"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decode(String.self, forKey: .description)
        inputSchema = try container.decode(MCPSchema.self, forKey: .inputSchema)
        outputSchema = try container.decodeIfPresent(MCPSchema.self, forKey: .outputSchema)
        annotations = try container.decodeIfPresent(MCPToolAnnotations.self, forKey: .annotations)
            ?? MCPToolAnnotations()

        if let meta = try? container.nestedContainer(keyedBy: MetaKeys.self, forKey: .meta) {
            requiresUserInteraction = try meta.decodeIfPresent(Bool.self, forKey: .requiresUserInteraction) ?? false
        } else {
            requiresUserInteraction = false
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(description, forKey: .description)
        try container.encode(inputSchema, forKey: .inputSchema)
        try container.encodeIfPresent(outputSchema, forKey: .outputSchema)
        try container.encode(annotations, forKey: .annotations)

        var meta = container.nestedContainer(keyedBy: MetaKeys.self, forKey: .meta)
        try meta.encode(requiresUserInteraction, forKey: .requiresUserInteraction)
    }
}
