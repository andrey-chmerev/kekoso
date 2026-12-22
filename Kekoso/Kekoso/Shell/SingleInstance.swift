//
//  SingleInstance.swift
//  Kekoso
//

import AppKit
import Foundation
import os

/// Кто работает, когда копий приложения запущено больше одной.
///
/// Вопрос не теоретический. Kekoso ставит **глобальный** `CGEventTap`, и тап, поднятый первым,
/// решает судьбу события за всех: `EventTapHotkeyMonitor.respond` возвращает `nil` для своего
/// сочетания, то есть съедает событие, и до второй копии оно не доходит вовсе. Поле 2026-09-01:
/// рядом с установленным приложением сутки работала сборка из DerivedData — она перехватывала
/// хоткей записи созвона и стартовала запись у себя, а в установленной копии не происходило
/// ничего. Со стороны это выглядело как «после обновления сломалось», и найти причину без
/// логов было нечем: обе копии живы, обе «работают».
///
/// Тап — не единственный общий ресурс: копии делят один домен `UserDefaults` (назначения
/// сочетаний, выбранная модель), одну папку записей и один сокет MCP. Разойтись они могут
/// молча в любой из этих точек.
nonisolated enum SingleInstanceLogic {
    /// Что делать текущему, только что запустившемуся процессу.
    enum Decision: Equatable {
        /// Копия одна — работаем.
        case proceed
        /// Копия уже работает: показать её человеку и уйти, не поднимая ни тапа, ни сокета.
        case yield(to: Int32)
    }

    /// Переменная окружения, отключающая уступку.
    ///
    /// Нужна ровно для разработки: собранная в Xcode копия и установленная в `/Applications`
    /// несут один bundle id, и без этого клапана запуск из Xcode поверх работающего
    /// приложения молча завершался бы — то есть защита от второй копии сама ломала бы
    /// единственный сценарий, в котором вторая копия нужна. Ставится в схеме Xcode, а не
    /// проверкой `#if DEBUG`: конфигурация сборки и намерение запустить вторую копию — разные
    /// вещи, и Debug-сборка, запущенная у человека мимо Xcode, должна уступать так же, как
    /// Release.
    static let overrideEnvironmentKey = "KEKOSO_ALLOW_MULTIPLE_INSTANCES"

    /// Переменная, которую ставит сам XCTest/Swift Testing. Тестовый хост — это тоже копия
    /// приложения с тем же bundle id, и уступка ей стоила бы всего прогона: раннер завершился
    /// бы с кодом 0, не успев установить соединение (`Early unexpected exit` — ровно то, что
    /// случилось при первом же прогоне после этой проверки). Тап тестовый хост не поднимает —
    /// `AppEnvironment` целиком в тестах не собирается, — так что отбирать у работающей копии
    /// ему нечего. Тот же признак прогона, что уже используется в `Localized`.
    private static let testRunnerEnvironmentKey = "XCTestConfigurationFilePath"

    /// Решение по списку **чужих** живых процессов с тем же bundle id (свой в списке не
    /// участвует — его отсеивает вызывающий).
    ///
    /// Уступает всегда тот, кто запускается сейчас, а не тот, кто старше: только что
    /// запустившийся процесс ещё ничего не держит — ни тапа, ни записи, ни открытых окон, — и
    /// его уход не отнимает у человека работу, которая уже идёт.
    static func decision(otherInstancePIDs: [Int32], environment: [String: String]) -> Decision {
        guard environment[testRunnerEnvironmentKey] == nil else { return .proceed }
        guard !isOverridden(environment: environment) else { return .proceed }
        // Наименьший pid, а не первый попавшийся: выбирать не из чего (копия обычно ровно
        // одна), но результат обязан быть одинаковым при одном и том же входе, а порядок
        // `NSRunningApplication.runningApplications` ничем не гарантирован.
        guard let owner = otherInstancePIDs.min() else { return .proceed }
        return .yield(to: owner)
    }

    /// Снят ли запрет на вторую копию. Значения `0`, `false`, `no` и пустая строка читаются как
    /// «нет»: переменная, выставленная в `0`, не должна включать то, что она называет
    /// выключенным.
    static func isOverridden(environment: [String: String]) -> Bool {
        guard let raw = environment[overrideEnvironmentKey]?.lowercased() else { return false }
        return !["", "0", "false", "no"].contains(raw)
    }
}

/// Применение решения к живой системе — всё, что `SingleInstanceLogic` намеренно не знает:
/// свой pid, список процессов, активация чужого окна и выход.
@MainActor
enum SingleInstanceGuard {
    private static let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "single-instance")

    /// Уступает уже работающей копии, если она есть. Зовётся первой строкой `KekosoApp.init()` —
    /// до того, как соберётся `AppEnvironment`: выйти нужно раньше, чем поднимутся тап, сокет
    /// MCP и наблюдатель за папкой, иначе уходящая копия успеет отобрать их у той, что
    /// работает.
    ///
    /// Обновление через Sparkle сюда не попадает: установщик дожидается фактического выхода
    /// старого процесса и только потом запускает новый, так что к моменту этой проверки живой
    /// копии уже нет. Завершающиеся процессы отсеиваются отдельно (`isTerminated`) — на случай,
    /// если выход старой копии ещё не довёл до конца.
    static func yieldIfAlreadyRunning() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ownPID && !$0.isTerminated }

        let decision = SingleInstanceLogic.decision(
            otherInstancePIDs: others.map(\.processIdentifier),
            environment: ProcessInfo.processInfo.environment
        )

        guard case .yield(let owner) = decision else { return }

        logger.warning("another Kekoso is already running (pid \(owner, privacy: .public)), yielding")
        // Показать работающую копию, а не уйти молча: человек запустил приложение и обязан
        // увидеть результат — иначе второй щелчок по иконке выглядит как «не запускается».
        others.first { $0.processIdentifier == owner }?.activate()
        exit(0)
    }
}
