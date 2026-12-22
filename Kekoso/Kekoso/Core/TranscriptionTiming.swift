//
//  TranscriptionTiming.swift
//  Kekoso
//

import Foundation
import os

/// Секундомер одной фазы задачи очереди.
///
/// `ContinuousClock`, а не `Date`: он не зависит от перевода системных часов и от засыпания
/// машины между началом и концом фазы — замер длинной загрузки не имеет права стать
/// отрицательным из-за того, что часы подвинула синхронизация времени.
nonisolated struct PhaseTimer {
    private let start = ContinuousClock.now

    init() {}

    var elapsed: Duration { ContinuousClock.now - start }
}

/// Чистое форматирование замеров: сколько заняла каждая фаза и во сколько раз распознавание
/// быстрее реального времени.
///
/// Отдельно от логгера и от самих фаз — чтобы формат строки проверялся тестами, а не глазами
/// в Console.app (тот же приём, что у остальной логики решений в проекте).
///
/// Зачем это вообще: «транскрибация из YouTube долго» — ощущение, по которому нельзя выбрать,
/// что чинить. Извлечение потока, скачивание дорожки и само распознавание тянут время
/// по-разному, и правка не в ту фазу ничего не изменит.
nonisolated enum TranscriptionTimingLogic {
    /// Одна фаза: имя и сколько она заняла.
    struct Phase: Equatable {
        let name: String
        let duration: Duration

        init(_ name: String, _ duration: Duration) {
            self.name = name
            self.duration = duration
        }
    }

    /// Длительность в секундах. `Duration` хранит целые секунды и аттосекунды отдельно —
    /// дробная часть без второго слагаемого потерялась бы целиком.
    static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    /// Во сколько раз распознавание быстрее реального времени: 10 минут звука за минуту — это
    /// «10.0×». `nil`, когда длительность неизвестна или работа заняла нулевое время, — делить
    /// на ноль и печатать бесконечность в лог незачем.
    static func realtimeFactor(work: Duration, mediaDuration: TimeInterval?) -> Double? {
        guard let mediaDuration, mediaDuration > 0 else { return nil }
        let workSeconds = seconds(work)
        guard workSeconds > 0 else { return nil }
        return mediaDuration / workSeconds
    }

    /// Строка замера для лога: фазы по порядку, затем итог и, если известна длительность
    /// звука, — во сколько раз распознавание обогнало реальное время.
    ///
    /// Одна строка, а не событие на фазу: фазы одной задачи нужно читать вместе, иначе в общем
    /// потоке Console.app они разъезжаются между записями других подсистем.
    static func summary(
        label: String,
        phases: [Phase],
        total: Duration,
        mediaDuration: TimeInterval? = nil,
        realtimePhase: String? = nil
    ) -> String {
        var parts = phases.map { "\($0.name) \(format(seconds($0.duration)))" }
        parts.append("total \(format(seconds(total)))")

        if let mediaDuration {
            parts.append("media \(format(mediaDuration))")
        }
        let measured = realtimePhase.flatMap { name in phases.first { $0.name == name }?.duration } ?? total
        if let factor = realtimeFactor(work: measured, mediaDuration: mediaDuration) {
            parts.append("\(format(factor))× realtime")
        }
        return "\(label): " + parts.joined(separator: " | ")
    }

    /// Один знак после запятой: замеры фаз читают глазами, и третий знак секунды в них ничего
    /// не решает.
    private static func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}

/// Логгер замеров. Отдельная категория, чтобы поток фильтровался одной командой:
/// `log stream --predicate 'subsystem == "app.kekoso.Kekoso" AND category == "timing"'`.
nonisolated enum TranscriptionTimingLog {
    static let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "timing")
}
