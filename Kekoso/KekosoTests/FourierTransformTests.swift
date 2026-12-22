//
//  FourierTransformTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты преобразования Фурье — фундамента спектрального подавления эха.
///
/// Проверяется на сигналах с известным ответом: у дельты спектр плоский, у синуса на частоте бина
/// ровно один пик, а прямое и обратное преобразования подряд обязаны вернуть исходный сигнал.
/// Ошибка здесь не выглядела бы как ошибка — она выглядела бы как «эхо почему-то не вычитается»,
/// и искали бы её в подавителе.
@Suite("Преобразование Фурье (FourierTransform)")
struct FourierTransformTests {
    @Test("Длина, не равная степени двойки, отвергается")
    func nonPowerOfTwoIsRejected() {
        #expect(FourierTransform(size: 1000) == nil)
        #expect(FourierTransform(size: 0) == nil)
        #expect(FourierTransform(size: 1) == nil)
        #expect(FourierTransform(size: 1024) != nil)
    }

    @Test("Спектр единичного импульса плоский")
    func impulseHasFlatSpectrum() throws {
        let transform = try #require(FourierTransform(size: 16))
        var real = [Float](repeating: 0, count: 16)
        var imaginary = [Float](repeating: 0, count: 16)
        real[0] = 1

        transform.forward(real: &real, imaginary: &imaginary)

        for bin in 0..<16 {
            #expect(abs(real[bin] - 1) < 1e-5)
            #expect(abs(imaginary[bin]) < 1e-5)
        }
    }

    @Test("Синус на частоте бина даёт пик ровно в этом бине")
    func sineProducesSinglePeak() throws {
        let size = 64
        let bin = 5
        let transform = try #require(FourierTransform(size: size))

        var real = (0..<size).map { index in
            Float(sin(2 * Double.pi * Double(bin) * Double(index) / Double(size)))
        }
        var imaginary = [Float](repeating: 0, count: size)

        transform.forward(real: &real, imaginary: &imaginary)

        let magnitudes = (0..<size).map { (real[$0] * real[$0] + imaginary[$0] * imaginary[$0]).squareRoot() }
        // Пиков два — сам бин и его зеркало: спектр вещественного сигнала симметричен.
        let peak = magnitudes[bin]
        #expect(peak > Float(size) / 4)
        #expect(abs(magnitudes[size - bin] - peak) < 1e-3)

        for index in 0..<size where index != bin && index != size - bin {
            #expect(magnitudes[index] < peak / 100)
        }
    }

    @Test("Обратное преобразование возвращает исходный сигнал")
    func roundTripRestoresSignal() throws {
        let size = 256
        let transform = try #require(FourierTransform(size: size))

        let original = (0..<size).map { index -> Float in
            Float(sin(Double(index) * 0.37) + 0.4 * cos(Double(index) * 1.11))
        }
        var real = original
        var imaginary = [Float](repeating: 0, count: size)

        transform.forward(real: &real, imaginary: &imaginary)
        transform.inverse(real: &real, imaginary: &imaginary)

        for index in 0..<size {
            #expect(abs(real[index] - original[index]) < 1e-4)
            #expect(abs(imaginary[index]) < 1e-4)
        }
    }
}
