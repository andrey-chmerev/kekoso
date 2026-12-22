//
//  MCPSchema.swift
//  KekosoMCPKit
//

import Foundation

/// JSON Schema (2020-12), которым `MCPTool` описывает свои вход и выход.
///
/// Обёртка вокруг `MCPValue`, а не отдельное дерево типов `properties` / `items` / `enum`:
/// схема — произвольно вложенный чужой JSON, форма которого задаёт сам автор инструмента,
/// а не протокол. Заводить под неё выделенный тип на каждое ключевое слово стандарта значило
/// бы вслед за спецификацией переписывать её заново; вместо этого схема хранится как значение
/// и получает те же гарантии (`Sendable`, `Hashable`, канонический кодировщик), что и остальной
/// протокол, без второго парсера JSON.
public nonisolated struct MCPSchema: Sendable, Hashable {
    /// Схема как есть — валидный документ JSON Schema 2020-12.
    public let value: MCPValue

    public init(_ value: MCPValue) {
        self.value = value
    }
}

// MARK: - Codable

extension MCPSchema: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = try container.decode(MCPValue.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

// MARK: - Конструкторы

public extension MCPSchema {
    /// Схема JSON-объекта с фиксированным набором свойств.
    ///
    /// `additionalProperties` по умолчанию `false` — это расходится с умолчанием самого
    /// JSON Schema (там отсутствие ключа значит «разрешено что угодно ещё»), и расхождение
    /// намеренное. Аргумент вызова, которого схема не объявляла, почти всегда означает, что
    /// агент ошибся в имени поля или держит устаревшее представление об инструменте — закрытая
    /// схема ловит это сразу на стороне клиента, а не тихо принимает лишнее поле, которое
    /// инструмент дальше проигнорирует.
    static func object(
        properties: [String: MCPSchema],
        required: [String] = [],
        additionalProperties: Bool = false
    ) -> MCPSchema {
        var fields: [String: MCPValue] = [
            "type": "object",
            "properties": .object(properties.mapValues(\.value)),
            "additionalProperties": .bool(additionalProperties)
        ]
        if !required.isEmpty {
            fields["required"] = .array(required.map { .string($0) })
        }
        return MCPSchema(.object(fields))
    }

    /// Схема примитива с необязательным описанием поля — самый частый лист дерева `properties`.
    static func primitive(_ type: String, description: String? = nil) -> MCPSchema {
        var fields: [String: MCPValue] = ["type": .string(type)]
        if let description {
            fields["description"] = .string(description)
        }
        return MCPSchema(.object(fields))
    }
}
