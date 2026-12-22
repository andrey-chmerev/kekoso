//
//  FourierTransform.swift
//  Kekoso
//

import Foundation

/// Быстрое преобразование Фурье по основанию 2 — численное ядро спектрального подавления эха.
///
/// **Почему своё, а не `Accelerate`.** vDSP считает то же самое быстрее, но платой за это идёт
/// работа с `DSPSplitComplex` и сырыми указателями в том самом коде, который решает, что человек
/// прочтёт в стенограмме. Здесь нужнее другое: чтобы преобразование можно было проверить тестом
/// на известных сигналах — дельта даёт плоский спектр, синус на частоте бина даёт один пик, а
/// прямое и обратное подряд возвращают исходный сигнал. Скорость на нашем объёме не решающая:
/// час разговора — около сотни тысяч кадров, и чистка идёт в фоне, пока человек занят другим.
///
/// Таблицы поворачивающих множителей и перестановки считаются **один раз на размер**: без этого
/// на каждый кадр приходилось бы пять тысяч вызовов `sin`/`cos`, и час записи чистился бы дольше,
/// чем распознавался.
nonisolated struct FourierTransform {
    /// Длина преобразования — обязательно степень двойки.
    let size: Int

    /// `cos(-2πk/size)` и `sin(-2πk/size)` для `k` в первой половине — поворачивающие множители
    /// всех стадий сразу: стадия длины `m` берёт каждый `size / m`-й элемент.
    private let cosine: [Float]
    private let sine: [Float]

    /// Куда переставить каждый отсчёт перед бабочками (обращение порядка битов индекса).
    private let reversedIndices: [Int]

    /// Создаёт преобразование длины `size`. `nil`, если длина не степень двойки: алгоритм по
    /// основанию 2 другого размера не считает, и молча округлять его было бы хуже, чем отказать.
    init?(size: Int) {
        guard size >= 2, size & (size - 1) == 0 else { return nil }

        self.size = size

        let half = size / 2
        var cosine = [Float](repeating: 0, count: half)
        var sine = [Float](repeating: 0, count: half)
        for index in 0..<half {
            let angle = -2 * Double.pi * Double(index) / Double(size)
            cosine[index] = Float(Foundation.cos(angle))
            sine[index] = Float(Foundation.sin(angle))
        }
        self.cosine = cosine
        self.sine = sine

        let bits = Int(log2(Double(size)).rounded())
        self.reversedIndices = (0..<size).map { index in
            var reversed = 0
            var value = index
            for _ in 0..<bits {
                reversed = (reversed << 1) | (value & 1)
                value >>= 1
            }
            return reversed
        }
    }

    /// Прямое преобразование на месте.
    func forward(real: inout [Float], imaginary: inout [Float]) {
        transform(real: &real, imaginary: &imaginary, isInverse: false)
    }

    /// Обратное преобразование на месте, уже поделённое на длину: `inverse(forward(x)) == x`.
    func inverse(real: inout [Float], imaginary: inout [Float]) {
        transform(real: &real, imaginary: &imaginary, isInverse: true)
    }

    private func transform(real: inout [Float], imaginary: inout [Float], isInverse: Bool) {
        guard real.count == size, imaginary.count == size else { return }

        real.withUnsafeMutableBufferPointer { realBuffer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                butterflies(real: realBuffer, imaginary: imaginaryBuffer, isInverse: isInverse)
            }
        }
    }

    /// Итеративный Кули — Тьюки: перестановка по обращённым битам, затем `log2(size)` стадий
    /// бабочек удвоенной длины.
    ///
    /// На указателях, а не на массивах: это внутренний цикл всей чистки, и проверка границ на
    /// каждом из десятков миллионов обращений — единственное место в этой задаче, где она
    /// действительно стоит заметного времени.
    private func butterflies(
        real: UnsafeMutableBufferPointer<Float>,
        imaginary: UnsafeMutableBufferPointer<Float>,
        isInverse: Bool
    ) {
        for index in 0..<size where reversedIndices[index] > index {
            let target = reversedIndices[index]
            real.swapAt(index, target)
            imaginary.swapAt(index, target)
        }

        var length = 2
        while length <= size {
            let half = length / 2
            let stride = size / length

            var block = 0
            while block < size {
                for offset in 0..<half {
                    let twiddle = offset * stride
                    let realFactor = cosine[twiddle]
                    // Обратное преобразование отличается от прямого только знаком мнимой части
                    // множителя — отдельной таблицы для него не нужно.
                    let imaginaryFactor = isInverse ? -sine[twiddle] : sine[twiddle]

                    let low = block + offset
                    let high = low + half

                    let realProduct = realFactor * real[high] - imaginaryFactor * imaginary[high]
                    let imaginaryProduct = realFactor * imaginary[high] + imaginaryFactor * real[high]

                    real[high] = real[low] - realProduct
                    imaginary[high] = imaginary[low] - imaginaryProduct
                    real[low] += realProduct
                    imaginary[low] += imaginaryProduct
                }
                block += length
            }
            length <<= 1
        }

        guard isInverse else { return }
        let scale = 1 / Float(size)
        for index in 0..<size {
            real[index] *= scale
            imaginary[index] *= scale
        }
    }
}
