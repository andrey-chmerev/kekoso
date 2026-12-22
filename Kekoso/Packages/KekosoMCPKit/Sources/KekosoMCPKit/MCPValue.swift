//
//  MCPValue.swift
//  KekosoMCPKit
//

import Foundation

/// Произвольное значение JSON — фундамент всех моделей протокола.
///
/// Существует потому, что MCP по своей природе нетипизирован там, где нам важнее всего:
/// `params` запроса, `arguments` вызова инструмента и `structuredContent` ответа — это
/// чужой JSON, форма которого задана схемой инструмента, а не типом Swift. Альтернатива —
/// `[String: Any]` — сделала бы всё это несравнимым, некодируемым напрямую и непроверяемым
/// тестом, а `Any` вдобавок не `Sendable`, и каждое пересечение границы актора требовало бы
/// обхода.
///
/// Целое и дробное разведены **намеренно**, хотя JSON их не различает: `requestID` и
/// `progressToken` клиенты присылают целыми, и вернуть `1.0` там, где пришла `1`, значит
/// не совпасть с тем, что клиент ждёт увидеть у себя. Разбор пробует `Int` раньше `Double`
/// по той же причине — и за пределами 2^53, где `Double` уже теряет единицы, это спасает
/// идентификатор запроса от молчаливого искажения.
///
/// Следствие, о котором надо знать: обход туда-обратно **не симметричен** для `.double`
/// с целым значением. `1.0` кодируется в JSON как `1` и возвращается как `.int(1)`,
/// потому что разделителя между ними в формате нет вовсе. Это не дефект разбора, а свойство
/// JSON; на чтение оно не влияет — аксессор `double` принимает и целое.
public nonisolated enum MCPValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([MCPValue])
    case object([String: MCPValue])
}

// MARK: - Аксессоры

public extension MCPValue {
    /// Строка — или `nil`, если значение другого вида. Аксессоры не приводят типы
    /// (`.int(1)` не станет `"1"`): аргумент инструмента, пришедший не того вида, — это
    /// ошибка вызывающего, и молча её починить значит скрыть от агента, что он ошибся.
    var string: String? { if case .string(let value) = self { return value } else { return nil } }
    var int: Int? { if case .int(let value) = self { return value } else { return nil } }
    var bool: Bool? { if case .bool(let value) = self { return value } else { return nil } }

    /// Дробное принимает и целое: `1` — законная запись для `1.0` там, где схема просит число.
    /// Обратной поблажки нет — см. doc-комментарий типа.
    var double: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    var array: [MCPValue]? { if case .array(let value) = self { return value } else { return nil } }
    var object: [String: MCPValue]? { if case .object(let value) = self { return value } else { return nil } }

    /// Поле объекта. `nil` и для «не объект», и для «нет такого ключа» — обе ситуации для
    /// вызывающего означают одно: обязательного аргумента нет.
    subscript(key: String) -> MCPValue? {
        guard case .object(let fields) = self else { return nil }
        return fields[key]
    }
}

// MARK: - Литералы

extension MCPValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
                    ExpressibleByFloatLiteral, ExpressibleByStringLiteral,
                    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: MCPValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, MCPValue)...) {
        self = .object(Dictionary(elements) { _, last in last })
    }
}

// MARK: - Codable

extension MCPValue: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([MCPValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: MCPValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Значение не является допустимым JSON"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

// MARK: - Канонический вид

public extension MCPValue {
    /// Кодировщик с **отсортированными ключами**, общий для всего MCP-контура.
    ///
    /// Сортировка здесь не косметика. Раздел MCP сравнивает сгенерированный конфиг с тем,
    /// что уже лежит у клиента, чтобы отличить «наша запись, ничего не переписываем» (AC19)
    /// от «чужая запись с тем же именем» (AC20). Порядок ключей в словаре Swift не определён,
    /// и без сортировки одна и та же запись выглядела бы по-разному от запуска к запуску —
    /// сравнение давало бы «не наша» на собственной же записи.
    ///
    /// `withoutEscapingSlashes` — чтобы абсолютные пути в конфиге читались человеком:
    /// он обязан увидеть точный конфиг до записи, а `\/\/Applications\/…` этому мешает.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder = JSONDecoder()
}
