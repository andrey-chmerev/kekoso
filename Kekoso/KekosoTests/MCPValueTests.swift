//
//  MCPValueTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

@Suite("MCPValue — значение JSON")
struct MCPValueTests {
    private func roundTrip(_ value: MCPValue) throws -> MCPValue {
        let data = try MCPValue.encoder.encode(value)
        return try MCPValue.decoder.decode(MCPValue.self, from: data)
    }

    @Test("Вложенные объекты и массивы переживают круговой прогон")
    func nestedRoundTrip() throws {
        let value: MCPValue = [
            "tool": "transcribe_file",
            "arguments": ["path": "/tmp/a.wav", "language": .null],
            "history": [1, 2.5, true, .null, ["nested": "yes"]]
        ]
        #expect(try roundTrip(value) == value)
    }

    // Главная ловушка типа: `progressToken` и `requestID` клиенты шлют целыми, и вернуть
    // их дробью — значит не совпасть с тем, что клиент ждёт увидеть у себя.
    @Test("Целое остаётся целым, в том числе за пределами точности Double")
    func integerStaysInteger() throws {
        #expect(try roundTrip(.int(1)) == .int(1))
        #expect(try roundTrip(.int(0)) == .int(0))
        // За 2^53 начинается диапазон, где Double уже теряет единицы: пройди значение
        // через `.double`, и `requestID` вернулся бы клиенту изменённым.
        #expect(try roundTrip(.int(-9_007_199_254_740_993)) == .int(-9_007_199_254_740_993))
        #expect(try roundTrip(.int(9_007_199_254_740_993)) == .int(9_007_199_254_740_993))
    }

    // Обратной симметрии нет и быть не может: в JSON `1.0` и `1` — одно и то же число,
    // и разделителя между ними в формате не существует. Значит контракт типа такой:
    // целочисленное дробное после обхода становится `.int`. Это записано тестом намеренно,
    // чтобы следующий человек не принял поведение за баг и не «починил» его обратно.
    // На чтение это не влияет — аксессор `.double` принимает и `.int` (см. сам тип).
    @Test("Дробное с целым значением схлопывается в целое, дробное — остаётся дробным")
    func integralDoubleCollapses() throws {
        #expect(try roundTrip(.double(1.0)) == .int(1))
        #expect(try roundTrip(.double(2.5)) == .double(2.5))
        #expect(try roundTrip(.double(-0.75)) == .double(-0.75))
        #expect(try roundTrip(.double(1.0)).double == 1.0)
    }

    // Каталог инструментов и сниппеты конфигов сравниваются с тем, что уже лежит у клиента
    // (AC19: «наша запись, ничего не переписываем»). Сравнение строк развалится, если порядок
    // ключей будет меняться от запуска к запуску, — поэтому канонический вид фиксируется здесь.
    @Test("Ключи объекта кодируются в стабильном порядке")
    func stableKeyOrder() throws {
        let value: MCPValue = ["zebra": 1, "alpha": 2, "middle": 3]
        let first = try MCPValue.encoder.encode(value)
        let second = try MCPValue.encoder.encode(value)
        #expect(first == second)
        #expect(String(bytes: first, encoding: .utf8) == #"{"alpha":2,"middle":3,"zebra":1}"#)
    }

    @Test("Аксессоры отдают значение нужного типа и nil для чужого")
    func accessors() {
        let value: MCPValue = ["path": "/tmp/a.wav", "count": 3, "ok": true]
        #expect(value["path"]?.string == "/tmp/a.wav")
        #expect(value["count"]?.int == 3)
        #expect(value["ok"]?.bool == true)
        #expect(value["path"]?.int == nil)
        #expect(value["missing"] == nil)
    }

    @Test("Пустые объект и массив отличимы друг от друга и от null")
    func emptyContainers() throws {
        #expect(try roundTrip(.object([:])) == .object([:]))
        #expect(try roundTrip(.array([])) == .array([]))
        #expect(MCPValue.object([:]) != MCPValue.array([]))
        #expect(MCPValue.object([:]) != MCPValue.null)
    }
}
