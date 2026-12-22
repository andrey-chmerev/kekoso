//
//  EchoAlignmentLogic.swift
//  Kekoso
//

import Foundation

/// Насколько микрофонная дорожка отстаёт от системной и есть ли между ними эхо вообще.
///
/// Первый шаг чистки. Без наушников микрофон слышит собеседника из динамиков, но слышит его
/// **позже**: звук успевает пройти буфер вывода, воздух и вернуться. Пока эта задержка не найдена,
/// вычитать нечего — системная дорожка и её эхо в микрофоне просто не совпадают во времени.
///
/// Заодно этот шаг отвечает на более важный вопрос: **нужно ли чистить**. Если человек в
/// наушниках, микрофон динамиков не слышит, корреляции между дорожками нет, и трогать запись
/// нельзя — любая обработка чистого сигнала может только испортить его.
///
/// Считается не по самим сэмплам, а по **огибающей громкости**. Так надёжнее: обе дорожки
/// закодированы AAC, а он меняет форму волны (фазы, тонкую структуру) сильнее, чем громкость.
/// Корреляция огибающих переживает сжатие, корреляция сэмплов — не всегда.
nonisolated enum EchoAlignmentLogic {
    /// Шаг огибающей — 10 мс.
    ///
    /// Точнее не нужно: подавление работает окнами по 64 мс, и задержка внутри одного окна для
    /// него неразличима. Крупнее — начали бы промахиваться мимо окна.
    static let envelopeStep: TimeInterval = 0.01

    /// Максимальная задержка, которую имеет смысл искать, — полсекунды.
    ///
    /// Путь «буфер вывода → динамик → воздух → микрофон» укладывается в десятки миллисекунд даже
    /// с запасом на Bluetooth-наушники и внешнюю звуковую карту. Полсекунды — заведомо больше
    /// любого реального пути; всё, что дальше, — уже не эхо, а совпадение.
    static let maximumDelay: TimeInterval = 0.5

    /// Корреляция, ниже которой считается, что эха нет.
    ///
    /// Порог низкий намеренно. Микрофонная дорожка — это эхо **плюс** голос человека, и голос
    /// разбавляет совпадение: даже явное эхо редко даёт больше 0,5. А вот две независимые дорожки
    /// (человек в наушниках) стабильно держатся около нуля — промежуток между этими случаями
    /// широкий, и 0,3 лежит в нём.
    static let minimumCorrelation = 0.3

    /// Корреляция **формы волны**, ниже которой вычитание бессмысленно.
    ///
    /// Совпадения громкостей мало. Вычитать эхо можно только тогда, когда микрофон записал ту же
    /// форму волны, что играла в динамиках, — а это бывает не всегда: встроенный микрофон Mac при
    /// включённом «Голосовой изоляции» сам подавляет и перекраивает посторонние звуки, и от
    /// системного сигнала в дорожке остаётся узнаваемая громкость при неузнаваемой форме. Живая
    /// запись 2026-08-29 именно такая: корреляция громкостей 0,63 при корреляции формы 0,06.
    /// Вычитать в этом случае нечего — попытка только испортила бы голос человека.
    static let minimumWaveformCorrelation = 0.2

    /// В каких пределах вокруг грубой оценки уточняется задержка по форме волны.
    ///
    /// Ровно шаг огибающей: грубая оценка не может ошибиться сильнее, а искать шире значило бы
    /// дать поиску возможность найти «совпадение» в случайном месте.
    static let refinementWindow: TimeInterval = envelopeStep

    /// Длина куска, на котором сравниваются формы волны, — три секунды при 16 кГц.
    static let comparisonLength = 3 * 16000

    /// Сколько отсчётов огибающей нужно, чтобы вывод что-то значил, — три секунды.
    ///
    /// На более коротком куске случайное совпадение двух разговоров вполне может перевалить
    /// порог, а цена ошибки здесь несимметрична: лишняя чистка портит чистый звук.
    static let minimumEnvelopeLength = 300

    /// Задержка микрофонной дорожки относительно системной, в сэмплах.
    ///
    /// - Returns: задержку в сэмплах или `nil`, если эха в микрофоне нет (наушники, выключенные
    ///   динамики, слишком короткая запись) — а значит, чистить нечего.
    static func delay(microphone: [Float], reference: [Float], sampleRate: Double) -> Int? {
        guard sampleRate > 0 else { return nil }

        let microphoneEnvelope = envelope(of: microphone, sampleRate: sampleRate)
        let referenceEnvelope = envelope(of: reference, sampleRate: sampleRate)
        guard microphoneEnvelope.count >= minimumEnvelopeLength,
              referenceEnvelope.count >= minimumEnvelopeLength else { return nil }

        let maximumLag = Int((maximumDelay / envelopeStep).rounded())
        var bestLag = 0
        var bestScore = 0.0

        // Отрицательные задержки не рассматриваются вовсе: эхо не может прозвучать в микрофоне
        // раньше, чем система его воспроизвела. Искать там значило бы дать алгоритму возможность
        // «найти» эхо в собственном голосе человека, попавшем в динамики собеседника.
        for lag in 0...maximumLag {
            let score = correlation(microphoneEnvelope, referenceEnvelope, lag: lag)
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }

        guard bestScore >= minimumCorrelation else { return nil }

        let coarse = Int((Double(bestLag) * envelopeStep * sampleRate).rounded())
        return refine(coarse: coarse, microphone: microphone, reference: reference, sampleRate: sampleRate)
    }

    /// Уточняет задержку по форме волны и заодно решает, годится ли она для вычитания.
    ///
    /// - Returns: уточнённую задержку или `nil`, если формы волны не связаны — тогда линейное
    ///   вычитание невозможно в принципе, и запись нужно оставить как есть.
    static func refine(
        coarse: Int,
        microphone: [Float],
        reference: [Float],
        sampleRate: Double
    ) -> Int? {
        let window = Int((refinementWindow * sampleRate).rounded())
        let lower = max(0, coarse - window)
        let upper = coarse + window

        // В два этапа: сперва редкой сеткой по всему окну, затем вплотную вокруг найденного.
        // Сплошной перебор всех трёхсот сдвигов считал бы корреляцию впятеро дольше, а разницы
        // в ответе не давал: корреляция вокруг верного сдвига меняется плавно.
        let (roughLag, _) = search(microphone, reference, from: lower, to: upper, step: coarseStep)
        let (bestLag, bestScore) = search(
            microphone,
            reference,
            from: max(0, roughLag - coarseStep),
            to: roughLag + coarseStep,
            step: 1
        )

        guard bestScore >= minimumWaveformCorrelation else { return nil }
        return bestLag
    }

    /// Шаг редкой сетки при уточнении — половина миллисекунды.
    static let coarseStep = 8

    private static func search(
        _ microphone: [Float],
        _ reference: [Float],
        from lower: Int,
        to upper: Int,
        step: Int
    ) -> (lag: Int, score: Double) {
        var bestLag = lower
        var bestScore = 0.0

        var lag = lower
        while lag <= upper {
            let score = abs(waveformCorrelation(microphone, reference, lag: lag))
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
            lag += step
        }
        return (bestLag, bestScore)
    }

    /// Корреляция самих сэмплов на самом громком участке записи.
    ///
    /// Считается не по всей записи, а по одному куску из середины: трёх секунд хватает, чтобы
    /// отличить настоящую связь от её отсутствия, а полный проход по часовому разговору на каждом
    /// из трёхсот проверяемых сдвигов стоил бы дороже всей остальной чистки вместе взятой.
    static func waveformCorrelation(_ microphone: [Float], _ reference: [Float], lag: Int) -> Double {
        let available = min(microphone.count - lag, reference.count)
        guard available > 0 else { return 0 }

        let length = min(available, comparisonLength)
        let start = max(0, (available - length) / 2)

        var product = 0.0
        var microphoneEnergy = 0.0
        var referenceEnergy = 0.0

        for index in start..<(start + length) {
            let left = Double(microphone[index + lag])
            let right = Double(reference[index])
            product += left * right
            microphoneEnergy += left * left
            referenceEnergy += right * right
        }

        let norm = (microphoneEnergy * referenceEnergy).squareRoot()
        guard norm > 0 else { return 0 }
        return product / norm
    }

    /// Огибающая громкости: RMS в окнах по `envelopeStep`, с вычтенным средним.
    ///
    /// Среднее вычитается, чтобы корреляция мерила совпадение **изменений** громкости, а не факт
    /// того, что оба сигнала неотрицательны. Без этого любые две дорожки с речью коррелировали бы
    /// заметно выше нуля просто потому, что в обеих есть звук.
    static func envelope(of samples: [Float], sampleRate: Double) -> [Double] {
        let window = Int((envelopeStep * sampleRate).rounded())
        guard window > 0, samples.count >= window else { return [] }

        var values: [Double] = []
        values.reserveCapacity(samples.count / window)

        var start = 0
        while start + window <= samples.count {
            var sumOfSquares = 0.0
            for index in start..<(start + window) {
                let sample = Double(samples[index])
                sumOfSquares += sample * sample
            }
            values.append((sumOfSquares / Double(window)).squareRoot())
            start += window
        }

        let mean = values.reduce(0, +) / Double(values.count)
        return values.map { $0 - mean }
    }

    /// Нормированная корреляция огибающих при сдвиге микрофона на `lag` отсчётов вперёд.
    ///
    /// Нормировка обязательна: без неё сравнение сдвигов превратилось бы в сравнение громкостей,
    /// и алгоритм всегда выбирал бы самый громкий участок вместо самого похожего.
    static func correlation(_ microphone: [Double], _ reference: [Double], lag: Int) -> Double {
        let count = min(microphone.count - lag, reference.count)
        guard count > 0 else { return 0 }

        var product = 0.0
        var microphoneEnergy = 0.0
        var referenceEnergy = 0.0

        for index in 0..<count {
            let left = microphone[index + lag]
            let right = reference[index]
            product += left * right
            microphoneEnergy += left * left
            referenceEnergy += right * right
        }

        let norm = (microphoneEnergy * referenceEnergy).squareRoot()
        guard norm > 0 else { return 0 }
        return product / norm
    }
}
