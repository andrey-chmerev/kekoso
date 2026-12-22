//
//  EchoTestSignals.swift
//  KekosoTests
//

import Foundation

/// Синтетические сигналы для тестов эхоподавления.
///
/// Настоящую запись созвона в тесты не положишь — она весит мегабайты, зависит от модели
/// распознавания и от того, кто и что в неё наговорил. Зато эхо устроено просто: это тот же
/// сигнал, задержанный и приглушённый, — и такой сигнал синтезируется точно, с заранее
/// известным правильным ответом.
///
/// Речеподобность здесь не украшение: подавление работает по полосам частот, а поиск задержки — по
/// огибающей громкости. На ровном синусе оба выглядели бы работающими, ничего не проверяя.
enum EchoTestSignals {
    /// Речеподобный сигнал: гармоники плавающего основного тона, нарезанные на «слоги» с паузами.
    ///
    /// `variant` меняет и тон, и ритм слогов — два разных варианта некоррелированы, как речь двух
    /// разных людей.
    static func speech(seconds: Double, sampleRate: Double, variant: Int = 0) -> [Float] {
        let count = Int(seconds * sampleRate)
        let syllable = 0.25 + 0.06 * Double(variant)
        let phase = Double(variant) * 0.83
        let base = 110.0 + 37.0 * Double(variant)

        return (0..<count).map { index in
            let time = Double(index) / sampleRate
            let position = (time + phase).truncatingRemainder(dividingBy: syllable) / syllable

            // Пауза между слогами — четверть периода: без неё огибающая была бы ровной, и поиск
            // задержки сравнивал бы константы.
            guard position < 0.75 else { return 0 }
            let envelope = 0.5 - 0.5 * cos(2 * Double.pi * position / 0.75)

            let wobble: Double = 0.3 * sin(2 * Double.pi * 0.7 * time + phase)
            let frequency: Double = base * (1 + wobble)
            let angle: Double = 2 * Double.pi * frequency * time

            var tone: Double = sin(angle)
            tone += 0.5 * sin(2 * angle)
            tone += 0.3 * sin(3 * angle)

            return Float(envelope * tone * 0.3)
        }
    }

    /// Тот же сигнал, но с длинными паузами: человек в разговоре больше слушает, чем говорит.
    ///
    /// Паузы — не декорация. Эхоподавитель учится на тех участках, где звучит **только** эхо, и
    /// запись, где человек говорит без остановки поверх собеседника, для него принципиально
    /// неразрешима: отличить голос от эха там не по чему. В настоящем созвоне такие участки есть
    /// всегда, и тест обязан воспроизводить именно это, иначе он проверяет невозможное.
    static func speaking(_ samples: [Float], sampleRate: Double, share: Double = 0.3) -> [Float] {
        let period = 3.0
        return samples.enumerated().map { index, sample in
            let time = Double(index) / sampleRate
            return time.truncatingRemainder(dividingBy: period) < period * share ? sample : 0
        }
    }

    /// Тот же сигнал, задержанный и приглушённый, — то, чем эхо и является.
    static func echo(of samples: [Float], delay: Int, gain: Float) -> [Float] {
        var result = [Float](repeating: 0, count: samples.count)
        for index in delay..<samples.count {
            result[index] = samples[index - delay] * gain
        }
        return result
    }

    static func mixed(_ left: [Float], _ right: [Float]) -> [Float] {
        var result = [Float](repeating: 0, count: max(left.count, right.count))
        for index in 0..<left.count {
            result[index] += left[index]
        }
        for index in 0..<right.count {
            result[index] += right[index]
        }
        return result
    }

    /// Средняя энергия участка — мера, в которой считается подавление.
    static func energy(_ samples: [Float], from start: Int, to end: Int) -> Double {
        let lower = max(0, start)
        let upper = min(samples.count, end)
        guard upper > lower else { return 0 }

        var total = 0.0
        for index in lower..<upper {
            total += Double(samples[index]) * Double(samples[index])
        }
        return total / Double(upper - lower)
    }
}
