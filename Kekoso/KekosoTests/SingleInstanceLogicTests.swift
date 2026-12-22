//
//  SingleInstanceLogicTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

/// Тесты решения «работать или уступить», когда копий приложения запущено больше одной.
/// Сам уход (активация чужого окна и `exit`) не проверяется — это `SingleInstanceGuard`,
/// который по построению не возвращает управление; здесь проверяется решение, которое он
/// исполняет.
@Suite("Вторая копия приложения (SingleInstanceLogic)")
struct SingleInstanceLogicTests {
    @Test("копия одна — работаем")
    func aloneMeansProceed() {
        #expect(SingleInstanceLogic.decision(otherInstancePIDs: [], environment: [:]) == .proceed)
    }

    /// Поле 2026-09-01: рядом с установленным приложением сутки работала сборка из
    /// DerivedData — её тап съедал хоткей записи созвона, и в установленной копии не
    /// происходило ничего.
    @Test("копия уже работает — уступаем ей, а не поднимаем второй тап")
    func runningInstanceWins() {
        #expect(SingleInstanceLogic.decision(otherInstancePIDs: [4242], environment: [:]) == .yield(to: 4242))
    }

    @Test("выбор копии не зависит от порядка, в котором система перечислила процессы")
    func choiceIsDeterministic() {
        let ascending = SingleInstanceLogic.decision(otherInstancePIDs: [100, 200, 300], environment: [:])
        let shuffled = SingleInstanceLogic.decision(otherInstancePIDs: [300, 100, 200], environment: [:])

        #expect(ascending == shuffled)
        #expect(ascending == .yield(to: 100))
    }

    @Test("переменная окружения разработчика снимает уступку")
    func overrideKeepsBothInstances() {
        let environment = [SingleInstanceLogic.overrideEnvironmentKey: "1"]

        #expect(SingleInstanceLogic.decision(otherInstancePIDs: [4242], environment: environment) == .proceed)
    }

    @Test("тестовый прогон не уступает — иначе раннер уходит, не начав работу")
    func testRunnerNeverYields() {
        // Первый же прогон после появления этой проверки упал с `Early unexpected exit`:
        // тестовый хост несёт тот же bundle id, что и установленное приложение, и честно
        // уступил ему место.
        let environment = ["XCTestConfigurationFilePath": "/tmp/whatever.xctestconfiguration"]

        #expect(SingleInstanceLogic.decision(otherInstancePIDs: [4242], environment: environment) == .proceed)
    }

    @Test("выключенная переменная не включает вторую копию")
    func disabledOverrideIsNotAnOverride() {
        for value in ["0", "false", "no", "NO", ""] {
            let environment = [SingleInstanceLogic.overrideEnvironmentKey: value]

            #expect(
                SingleInstanceLogic.decision(otherInstancePIDs: [4242], environment: environment) == .yield(to: 4242),
                "значение «\(value)» называет клапан выключенным и не должно его открывать"
            )
        }
    }
}
