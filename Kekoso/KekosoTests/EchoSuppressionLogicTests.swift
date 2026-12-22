//
//  EchoSuppressionLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты вычитания эха из микрофонной дорожки.
///
/// Проверяются обе половины обещания, и вторая важнее первой: эхо должно уйти, **а голос человека
/// должен остаться**. Подавитель, который глушит всё подряд, прошёл бы проверку на подавление и
/// оставил бы человека без его собственных реплик — ровно та беда, ради которой всё это делалось,
/// только зеркальная.
///
/// Отдельная история — устойчивость. Первая версия фильтра расходилась и делала дорожку **громче**
/// на 50 дБ: шаг NLMS делился на энергию полосы, а в тихой полосе она ничтожна. Ошибка не
/// проявлялась ни в сборке, ни в предупреждениях компилятора — только в звуке. Поэтому здесь
/// проверяется не только «стало тише», но и «не стало громче ни при каких входных данных».
@Suite("Вычитание эха (EchoSuppressionLogic)")
struct EchoSuppressionLogicTests {
    private let sampleRate = 16000.0

    /// Энергия дорожки — мера, в которой считается подавление.
    private func energy(_ samples: [Float]) -> Double {
        EchoTestSignals.energy(samples, from: 0, to: samples.count)
    }

    @Test("Чистое эхо подавляется больше чем на 10 дБ")
    func echoIsSuppressed() {
        let delay = 320
        let system = EchoTestSignals.speech(seconds: 6, sampleRate: sampleRate)
        let microphone = EchoTestSignals.echo(of: system, delay: delay, gain: 0.5)

        let cleaned = EchoSuppressionLogic.suppress(microphone: microphone, reference: system, delay: delay)

        let suppression = 10 * log10(energy(microphone) / max(energy(cleaned), 1e-12))
        #expect(suppression > 10)
    }

    @Test("Голос человека там, где динамики молчат, остаётся нетронутым")
    func ownVoiceSurvivesSilentReference() {
        let voice = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate, variant: 2)
        let silence = [Float](repeating: 0, count: voice.count)

        let cleaned = EchoSuppressionLogic.suppress(microphone: voice, reference: silence, delay: 0)

        #expect(cleaned.count == voice.count)
        // Сборка кадров обратно точна по построению (корень из окна Ханна с шагом в полокна даёт
        // в сумме единицу), поэтому здесь уместен жёсткий порог, а не «примерно похоже».
        let error = zip(cleaned, voice).map { abs($0 - $1) }.max() ?? 0
        #expect(error < 1e-3)
    }

    @Test("Дорожка с эхом становится ближе к тому, что было бы в наушниках")
    func cleanedTrackIsCloserToOwnVoice() {
        // Двенадцать секунд — не запас на всякий случай, а необходимый минимум: фильтру нужно
        // около двух тысяч коэффициентов, и учится он только на тех кадрах, где человек молчит.
        // На семи секундах обучение не успевает сойтись, и чистка честно отменяет сама себя.
        let delay = 320
        let system = EchoTestSignals.speech(seconds: 12, sampleRate: sampleRate)
        let voice = EchoTestSignals.speaking(
            EchoTestSignals.speech(seconds: 12, sampleRate: sampleRate, variant: 2),
            sampleRate: sampleRate
        )
        let microphone = EchoTestSignals.mixed(EchoTestSignals.echo(of: system, delay: delay, gain: 0.5), voice)

        let cleaned = EchoSuppressionLogic.suppress(microphone: microphone, reference: system, delay: delay)

        // Прямая мера цели: насколько дорожка отличается от той, что записалась бы в наушниках.
        // До чистки это отличие — всё эхо целиком; после оно обязано заметно уменьшиться.
        let before = difference(microphone, voice)
        let after = difference(cleaned, voice)
        #expect(after < before / 4)
        // И голос при этом на месте, а не вырезан вместе с эхом.
        #expect(energy(cleaned) > energy(voice) / 2)
    }

    /// Средняя энергия разности двух дорожек.
    private func difference(_ left: [Float], _ right: [Float]) -> Double {
        let count = min(left.count, right.count)
        guard count > 0 else { return 0 }

        var total = 0.0
        for index in 0..<count {
            let delta = Double(left[index]) - Double(right[index])
            total += delta * delta
        }
        return total / Double(count)
    }

    @Test("Непрерывный двойной разговор запись не портит — чистка отменяется")
    func continuousDoubleTalkIsLeftAlone() {
        // Крайний случай: человек говорит поверх собеседника всю запись, и участков с одним лишь
        // эхом нет вовсе. Разделить голоса здесь невозможно, и правильный ответ — не трогать.
        let delay = 320
        let system = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate)
        let voice = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate, variant: 2)
        let microphone = EchoTestSignals.mixed(EchoTestSignals.echo(of: system, delay: delay, gain: 0.5), voice)

        let cleaned = EchoSuppressionLogic.suppress(microphone: microphone, reference: system, delay: delay)

        #expect(cleaned == microphone)
    }

    @Test("Дорожка никогда не становится громче — фильтр не расходится")
    func filterNeverAmplifies() {
        // Три входа, на которых расходилась первая версия: тихая система, система громче
        // микрофона и полное отсутствие связи между дорожками.
        let system = EchoTestSignals.speech(seconds: 2, sampleRate: sampleRate)
        let cases: [(microphone: [Float], reference: [Float])] = [
            (EchoTestSignals.speech(seconds: 2, sampleRate: sampleRate, variant: 1), system.map { $0 * 0.01 }),
            (system.map { $0 * 0.05 }, system),
            (EchoTestSignals.speech(seconds: 2, sampleRate: sampleRate, variant: 3), system)
        ]

        for (microphone, reference) in cases {
            let cleaned = EchoSuppressionLogic.suppress(microphone: microphone, reference: reference, delay: 0)
            #expect(energy(cleaned) <= energy(microphone) * 1.05)
        }
    }

    @Test("Длина дорожки не меняется")
    func lengthIsPreserved() {
        let system = EchoTestSignals.speech(seconds: 4, sampleRate: sampleRate)
        let microphone = EchoTestSignals.echo(of: system, delay: 100, gain: 0.5)

        let cleaned = EchoSuppressionLogic.suppress(microphone: microphone, reference: system, delay: 100)

        #expect(cleaned.count == microphone.count)
    }

    @Test("Пустая дорожка возвращается как есть")
    func emptyInputIsReturnedUnchanged() {
        #expect(EchoSuppressionLogic.suppress(microphone: [], reference: [1, 2, 3], delay: 0).isEmpty)
    }

    @Test("Выравнивание сдвигает системную дорожку ровно на задержку")
    func alignmentShiftsReference() {
        let aligned = EchoSuppressionLogic.align([1, 2, 3, 4], delay: 2, length: 6)

        #expect(aligned == [0, 0, 1, 2, 3, 4])
    }

    @Test("Выравнивание не выходит за длину микрофонной дорожки")
    func alignmentIsClippedToLength() {
        let aligned = EchoSuppressionLogic.align([1, 2, 3, 4], delay: 2, length: 4)

        #expect(aligned == [0, 0, 1, 2])
    }
}
