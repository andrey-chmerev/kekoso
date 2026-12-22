//
//  EchoSuppressionLogic.swift
//  Kekoso
//

import Foundation

/// Вычитание эха динамиков из микрофонной дорожки — второй и главный шаг чистки.
///
/// Здесь живёт обвязка: нарезка обеих дорожек на перекрывающиеся окна, преобразование в спектр и
/// сборка результата обратно. Само вычитание делает `AdaptiveEchoFilter`.
///
/// **Почему это можно делать после записи, а не в реальном времени.** VoIP-приложениям приходится
/// подавлять эхо на ходу, и оттуда все их трудности — задержка, дрейф часов, рассинхрон устройств.
/// У нас обе дорожки уже на диске, сняты с одного агрегатного устройства с общими часами и
/// компенсацией дрейфа, и торопиться некуда. Это ровно тот случай, когда трудная в реальном
/// времени задача становится посильной. Оттуда же и **два прохода**: фильтр сперва изучает эхо на
/// всей записи целиком и только потом её меняет — в реальном времени такой роскоши нет, а у нас
/// она стоит лишних полпроцента времени распознавания.
///
/// **Чего этот шаг не делает.** Он не восстанавливает голос человека там, где эхо его заглушило,
/// и не обещает чистоты студийной записи. Его мера успеха одна: чтобы модель распознавания
/// перестала слышать в микрофонной дорожке чужие слова.
nonisolated enum EchoSuppressionLogic {
    /// Длина окна анализа — 1024 отсчёта, то есть 64 мс при 16 кГц.
    ///
    /// Компромисс между разрешением по частоте и по времени: короче — полосы становятся слишком
    /// широкими, и вместе с эхом вырезается голос человека в соседних частотах; длиннее — окно
    /// начинает захватывать и речь, и паузу разом.
    static let frameSize = 1024

    /// Шаг между окнами — половина окна.
    ///
    /// Ровно половина не случайно: при таком шаге корень из окна Ханна, применённый и на анализе,
    /// и на синтезе, даёт в сумме единицу. Сигнал собирается обратно без нормировки и без
    /// «дыхания» громкости на стыках кадров.
    static let hopSize = 512

    /// Какую долю от общего уровня системной дорожки должен иметь кадр, чтобы считаться звучащим.
    ///
    /// В тихих кадрах эха взяться неоткуда, и трогать микрофон там нельзя: единственное, что
    /// вычитание сделало бы, — испортило чистый голос человека.
    static let referenceActivityShare: Float = 0.1

    /// Связь с системной дорожкой, ниже которой чистить нечего.
    static let minimumEchoCorrelation = 0.1

    /// На какую долю связь обязана ослабнуть, чтобы результат чистки был признан улучшением.
    static let minimumImprovementShare = 0.1

    /// Всё, что одинаково для обоих проходов по записи.
    private struct Pass {
        let transform: FourierTransform
        let window: [Float]
        let threshold: Float
        let frameCount: Int
        let length: Int
    }

    /// Убирает эхо системной дорожки из микрофонной.
    ///
    /// - Parameters:
    ///   - microphone: микрофонная дорожка.
    ///   - reference: системная дорожка — то, что звучало из динамиков.
    ///   - delay: задержка микрофона относительно системы в сэмплах (`EchoAlignmentLogic`).
    /// - Returns: микрофонная дорожка той же длины, с подавленным эхом.
    static func suppress(microphone: [Float], reference: [Float], delay: Int) -> [Float] {
        guard !microphone.isEmpty, let transform = FourierTransform(size: frameSize) else { return microphone }

        let aligned = align(reference, delay: delay, length: microphone.count)

        // Дополнение спереди: без него первый полукадр накрыт одним окном вместо двух, и запись
        // начиналась бы заметным затуханием.
        let padding = frameSize - hopSize
        let padded = [Float](repeating: 0, count: padding) + microphone
        let paddedReference = [Float](repeating: 0, count: padding) + aligned

        let pass = Pass(
            transform: transform,
            window: analysisWindow(),
            threshold: level(of: aligned) * referenceActivityShare,
            // Лишний кадр в конце — чтобы последние сэмплы записи были накрыты двумя окнами,
            // как и все остальные, и не затухали на самом обрыве.
            frameCount: (padded.count - 1) / hopSize + 2,
            length: ((padded.count - 1) / hopSize + 2) * hopSize + frameSize
        )

        var filter = AdaptiveEchoFilter(bins: frameSize / 2 + 1)
        // Обучающие проходы: фильтр находит путь эха по всей записи и ничего в ней не меняет.
        // Без них первые секунды разговора чистились бы недоученным фильтром — а это ровно то
        // начало созвона, где люди здороваются и договариваются, о чём говорить.
        //
        // Проход ровно один: второй по тем же данным замерен и выигрыша не даёт — фильтр
        // сходится с первого, а на записи, где сходиться не на чем (человек говорит без умолку),
        // не помогает и десятый.
        _ = run(pass, microphone: padded, reference: paddedReference, filter: &filter, producesOutput: false)

        let output = run(pass, microphone: padded, reference: paddedReference, filter: &filter, producesOutput: true)
        let cleaned = Array(output[padding..<(padding + microphone.count)])

        // Последняя проверка — «не навреди». Адаптивный фильтр вычитает предсказание эха, но если
        // эха в дорожке нет, предсказывать ему нечего, и вместо вычитания он добавляет к записи
        // собственное дрожание. `EchoAlignmentLogic` такие дорожки до сюда не пускает, но
        // полагаться на одну проверку в вопросе «испортить человеку запись разговора или нет»
        // неразумно.
        guard isImprovement(original: microphone, cleaned: cleaned, reference: aligned) else { return microphone }
        return cleaned
    }

    /// Стало ли в микрофонной дорожке меньше чужого.
    ///
    /// Меряется не громкость, а **связь с системной дорожкой**: насколько согласованно микрофон
    /// становится громче и тише вместе с динамиками. Именно эта связь и есть эхо, и именно её
    /// чистка обязана ослабить.
    ///
    /// Громкость для этого не годится, хотя и кажется очевидной мерой: эхо часто составляет лишь
    /// пятую часть энергии дорожки (человек говорит громче, чем звучат динамики), и полное его
    /// удаление меняет общую громкость на доли децибела — на глаз неотличимо от «ничего не
    /// произошло». Проверка по громкости отбрасывала как раз те случаи, ради которых всё делается.
    /// Знак корреляции здесь содержателен, и брать модуль было бы ошибкой: подавитель убирает эхо
    /// с запасом, поэтому в очищенной дорожке связь с системной обычно становится **отрицательной**
    /// — там, где динамики громче, микрофон приглушён сильнее. По модулю такая связь не слабее
    /// исходной, и проверка на модуль отвергала бы как раз удачную чистку.
    static func isImprovement(original: [Float], cleaned: [Float], reference: [Float]) -> Bool {
        let referenceEnvelope = envelope(of: reference)
        let before = correlation(envelope(of: original), referenceEnvelope)

        // Слабая связь до чистки означает, что эха в дорожке и не было: вычитать нечего, а любое
        // изменение в этом случае — только порча записи.
        guard before >= minimumEchoCorrelation else { return false }

        let after = correlation(envelope(of: cleaned), referenceEnvelope)
        guard after < before * (1 - minimumImprovementShare) else { return false }

        // И второе условие, независимое от первого: очищенная дорожка не может быть громче
        // исходной. Ослабевшая связь с системным звуком сама по себе ещё не означает удачу —
        // фильтр, разошедшийся на непрерывном двойном разговоре, тоже «разрывает связь», просто
        // добавляя поверх записи собственное дрожание.
        return level(of: cleaned) <= level(of: original)
    }

    /// Огибающая громкости по окнам в полкадра — та же мера, что в `EchoAlignmentLogic`, но без
    /// привязки к частоте дискретизации: здесь она не нужна, обе дорожки уже выровнены.
    private static func envelope(of samples: [Float]) -> [Double] {
        var values: [Double] = []
        values.reserveCapacity(samples.count / hopSize + 1)

        var start = 0
        while start + hopSize <= samples.count {
            var sumOfSquares = 0.0
            for index in start..<(start + hopSize) {
                sumOfSquares += Double(samples[index]) * Double(samples[index])
            }
            values.append((sumOfSquares / Double(hopSize)).squareRoot())
            start += hopSize
        }

        guard !values.isEmpty else { return [] }
        let mean = values.reduce(0, +) / Double(values.count)
        return values.map { $0 - mean }
    }

    private static func correlation(_ left: [Double], _ right: [Double]) -> Double {
        let count = min(left.count, right.count)
        guard count > 0 else { return 0 }

        var product = 0.0
        var leftEnergy = 0.0
        var rightEnergy = 0.0
        for index in 0..<count {
            product += left[index] * right[index]
            leftEnergy += left[index] * left[index]
            rightEnergy += right[index] * right[index]
        }

        let norm = (leftEnergy * rightEnergy).squareRoot()
        guard norm > 0 else { return 0 }
        return product / norm
    }

    /// Один проход по записи: кадр за кадром в спектр, через фильтр и обратно.
    private static func run(
        _ pass: Pass,
        microphone: [Float],
        reference: [Float],
        filter: inout AdaptiveEchoFilter,
        producesOutput: Bool
    ) -> [Float] {
        var output = [Float](repeating: 0, count: pass.length)

        var microphoneReal = [Float](repeating: 0, count: frameSize)
        var microphoneImaginary = [Float](repeating: 0, count: frameSize)
        var referenceReal = [Float](repeating: 0, count: frameSize)
        var referenceImaginary = [Float](repeating: 0, count: frameSize)

        for frame in 0..<pass.frameCount {
            let start = frame * hopSize
            for index in 0..<frameSize {
                let position = start + index
                microphoneReal[index] = position < microphone.count ? microphone[position] * pass.window[index] : 0
                microphoneImaginary[index] = 0
                referenceReal[index] = position < reference.count ? reference[position] * pass.window[index] : 0
                referenceImaginary[index] = 0
            }

            // Громкость кадра меряется до преобразования: после него в массиве лежит спектр,
            // и его «уровень» с уровнем звука не связан.
            let isReferenceActive = level(of: referenceReal) > pass.threshold

            pass.transform.forward(real: &microphoneReal, imaginary: &microphoneImaginary)
            pass.transform.forward(real: &referenceReal, imaginary: &referenceImaginary)

            filter.process(
                real: &microphoneReal,
                imaginary: &microphoneImaginary,
                reference: (referenceReal, referenceImaginary),
                isReferenceActive: isReferenceActive,
                applyOutput: producesOutput
            )

            guard producesOutput else { continue }
            pass.transform.inverse(real: &microphoneReal, imaginary: &microphoneImaginary)
            for index in 0..<frameSize {
                output[start + index] += microphoneReal[index] * pass.window[index]
            }
        }

        return output
    }

    /// Сдвигает системную дорожку на задержку эха и подгоняет её длину под микрофонную.
    ///
    /// Эхо в микрофоне на `delay` позже, чем в системе, — значит для сравнения кадр в кадр
    /// системную дорожку нужно сдвинуть вперёд ровно на столько же.
    static func align(_ reference: [Float], delay: Int, length: Int) -> [Float] {
        var aligned = [Float](repeating: 0, count: length)
        guard delay >= 0 else { return aligned }

        let available = min(length - delay, reference.count)
        guard available > 0 else { return aligned }

        for index in 0..<available {
            aligned[index + delay] = reference[index]
        }
        return aligned
    }

    /// Корень из окна Ханна — то самое окно, которое даёт единицу в сумме при шаге в полокна.
    static func analysisWindow() -> [Float] {
        (0..<frameSize).map { index in
            let hann = 0.5 - 0.5 * Foundation.cos(2 * Double.pi * Double(index) / Double(frameSize))
            return Float(hann.squareRoot())
        }
    }

    private static func level(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumOfSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumOfSquares / Float(samples.count)).squareRoot()
    }
}
