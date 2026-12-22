//
//  AdaptiveEchoFilter.swift
//  Kekoso
//

import Foundation

/// Адаптивный фильтр эха в частотной области — то, чем эхо оценивается и вычитается.
///
/// **Что он делает.** Для каждой полосы частот фильтр подбирает комплексный коэффициент — как
/// звук из динамиков доходит до микрофона: насколько тише и с каким сдвигом. Умножив на него
/// системный спектр, он получает предсказание эха и вычитает его из микрофонного спектра.
/// Коэффициенты подбираются на ходу, по нормализованному методу наименьших квадратов (NLMS).
///
/// **Почему коэффициентов несколько на полосу.** Звук приходит в микрофон не один раз: сначала
/// напрямую от динамика, потом отражённым от стола и стен. Хвост этих отражений тянется на
/// десятые доли секунды — дольше одного окна анализа. `taps` коэффициентов на полосу и есть эти
/// последовательные отражения, каждое со своим кадром задержки.
///
/// **Почему NLMS, а не оценка по громкости.** Первая версия подавителя сравнивала громкости
/// («во сколько раз микрофон тише системы») и на живой записи 2026-08-29 дала 1,5 дБ вместо
/// обещанных десяти: громкость эха меняется от полосы к полосе и от кадра к кадру, и любая
/// единственная оценка либо недооценивает эхо, либо режет голос. NLMS решает другую задачу —
/// минимизирует то, что осталось после вычитания, — и голос человека, не связанный с системным
/// звуком, эту оценку в среднем не смещает.
nonisolated struct AdaptiveEchoFilter {
    /// Сколько последовательных кадров системной дорожки участвует в предсказании эха.
    ///
    /// Четыре при шаге в 32 мс — около двухсот миллисекунд хвоста отражений. Этого хватает на
    /// комнату и стол; больше — только дороже, отражения к тому времени тише самого шума.
    static let taps = 4

    /// Скорость подстройки коэффициентов.
    ///
    /// NLMS устойчив при значениях от нуля до двух, но устойчивость — не единственное, что здесь
    /// важно: чем крупнее шаг, тем сильнее коэффициенты дрожат вокруг верного значения, и это
    /// дрожание вычитается из голоса человека. Половина выбрана по замеру на синтетическом
    /// созвоне (эхо −6 дБ, задержка 20 мс, обе дорожки через AAC 32 кбит/с): она даёт 24 дБ
    /// подавления при наименьшем вреде голосу из проверенных значений.
    static let stepSize: Float = 0.5

    /// Какую долю эха считать непредсказуемой.
    ///
    /// Линейный фильтр не может вычесть всё: динамик и микрофон нелинейны, а обе дорожки ещё и
    /// сжаты AAC. Остаток примерно на треть громче нуля — и его добивает мягкая маска в `process`.
    static let residualShare: Float = 0.3

    /// Нижний предел маски — минус 26 дБ вместо нуля, чтобы не появлялось «журчание»
    /// (musical noise) на месте полностью занулённых полос.
    static let residualFloor: Float = 0.05

    /// Доля средней энергии кадра, добавляемая в знаменатель шага.
    ///
    /// Не «защита от деления на ноль», а главное условие устойчивости. NLMS делит шаг на энергию
    /// системного сигнала в полосе — и в тихой полосе этот делитель ничтожен, отчего один кадр
    /// способен изменить коэффициент в тысячи раз. С абсолютной константой в знаменателе
    /// (1e-9, первая версия) фильтр расходился и делал дорожку **громче** на 50 дБ вместо того,
    /// чтобы её чистить. Поэтому знаменатель поднят до сотой доли средней энергии кадра: в
    /// звучащих полосах он ни на что не влияет, в тихих — не даёт шагу разогнаться.
    static let regularizationShare: Float = 0.01

    /// Потолок модуля коэффициента.
    ///
    /// Эхо не может быть вчетверо громче того, что играло в динамиках. Ограничение страхует от
    /// разгона на редких кадрах, где нормировки не хватило.
    static let maximumGain: Float = 4

    private let bins: Int

    /// Коэффициенты: `taps` наборов по `bins` комплексных чисел.
    private var weightsReal: [Float]
    private var weightsImaginary: [Float]

    /// Кольцевая история системных спектров — те самые задержанные копии, из которых собирается
    /// предсказание эха.
    private var historyReal: [Float]
    private var historyImaginary: [Float]
    private var writeIndex = 0

    init(bins: Int) {
        self.bins = bins
        let capacity = bins * Self.taps
        self.weightsReal = [Float](repeating: 0, count: capacity)
        self.weightsImaginary = [Float](repeating: 0, count: capacity)
        self.historyReal = [Float](repeating: 0, count: capacity)
        self.historyImaginary = [Float](repeating: 0, count: capacity)
    }

    /// Прогоняет кадр через фильтр: вычитает предсказанное эхо и подстраивает коэффициенты.
    ///
    /// - Parameters:
    ///   - real, imaginary: спектр микрофонного кадра. Заменяется на очищенный, если `applyOutput`.
    ///   - reference: спектр системного кадра.
    ///   - isReferenceActive: звучали ли динамики в этом кадре. В тишине фильтр не трогается:
    ///     подстраивать его не по чему, а вычитать нечего.
    ///   - applyOutput: писать ли результат обратно, и, обратной стороной, подстраивать ли
    ///     коэффициенты. `false` — обучающий проход: фильтр учится на всей записи, ничего в ней не
    ///     меняя. `true` — рабочий проход: коэффициенты уже найдены и **замораживаются**.
    ///
    /// Заморозка на рабочем проходе — не мелочь, а условие того, чтобы чистка не вредила. Пока
    /// коэффициенты подстраиваются, они дрожат вокруг верного значения, и это дрожание вычитается
    /// из голоса человека наравне с эхом: на синтетическом созвоне с постоянным двойным разговором
    /// адаптирующийся фильтр делал дорожку **громче** — добавленного дрожания было больше, чем
    /// убранного эха. Путь «динамик → микрофон» за время разговора не меняется (ноутбук стоит на
    /// столе), так что подстраивать фильтр по второму разу и незачем.
    mutating func process(
        real: inout [Float],
        imaginary: inout [Float],
        reference: (real: [Float], imaginary: [Float]),
        isReferenceActive: Bool,
        applyOutput: Bool
    ) {
        // История пополняется в любом кадре, включая тихие: она хранит задержанные копии
        // системного звука, и пропуск кадра сдвинул бы все задержки после паузы.
        writeIndex = (writeIndex + 1) % Self.taps
        let head = writeIndex * bins
        for bin in 0..<bins {
            historyReal[head + bin] = reference.real[bin]
            historyImaginary[head + bin] = reference.imaginary[bin]
        }

        guard isReferenceActive else { return }

        // Общий для кадра пол нормировки: считается по всему спектру, а не по полосе, — иначе
        // тихая полоса нормировала бы шаг сама на себя, с чего и начинается расхождение.
        var frameEnergy: Float = 0
        for bin in 0..<bins {
            frameEnergy += reference.real[bin] * reference.real[bin]
                + reference.imaginary[bin] * reference.imaginary[bin]
        }
        let floor = Self.regularizationShare * frameEnergy / Float(bins)

        for bin in 0..<bins {
            let echo = predict(bin: bin)

            let errorReal = real[bin] - echo.real
            let errorImaginary = imaginary[bin] - echo.imaginary

            guard applyOutput else {
                adapt(bin: bin, errorReal: errorReal, errorImaginary: errorImaginary, energy: echo.energy + floor)
                continue
            }

            let mask = residualMask(
                errorReal: errorReal,
                errorImaginary: errorImaginary,
                echoReal: echo.real,
                echoImaginary: echo.imaginary
            )
            write(bin: bin, real: &real, imaginary: &imaginary, value: (errorReal * mask, errorImaginary * mask))
        }
    }

    /// Предсказанное эхо в одной полосе.
    private struct Prediction {
        let real: Float
        let imaginary: Float

        /// Суммарная энергия системного сигнала по всем задержкам — та самая нормировка, от
        /// которой в NLMS буква «N».
        let energy: Float
    }

    /// Предсказание эха в полосе.
    private func predict(bin: Int) -> Prediction {
        var echoReal: Float = 0
        var echoImaginary: Float = 0
        var energy: Float = 0

        for tap in 0..<Self.taps {
            let index = ((writeIndex - tap + Self.taps) % Self.taps) * bins + bin
            let referenceReal = historyReal[index]
            let referenceImaginary = historyImaginary[index]
            let weightIndex = tap * bins + bin

            echoReal += weightsReal[weightIndex] * referenceReal - weightsImaginary[weightIndex] * referenceImaginary
            echoImaginary += weightsReal[weightIndex] * referenceImaginary
                + weightsImaginary[weightIndex] * referenceReal
            energy += referenceReal * referenceReal + referenceImaginary * referenceImaginary
        }

        return Prediction(real: echoReal, imaginary: echoImaginary, energy: energy)
    }

    /// Шаг NLMS: коэффициенты сдвигаются в сторону, уменьшающую остаток.
    private mutating func adapt(bin: Int, errorReal: Float, errorImaginary: Float, energy: Float) {
        guard energy > 0 else { return }
        let scale = Self.stepSize / energy

        for tap in 0..<Self.taps {
            let index = ((writeIndex - tap + Self.taps) % Self.taps) * bins + bin
            let referenceReal = historyReal[index]
            let referenceImaginary = historyImaginary[index]
            let weightIndex = tap * bins + bin

            // Сопряжённый системный спектр, умноженный на остаток, — направление наискорейшего
            // спуска для комплексного метода наименьших квадратов.
            weightsReal[weightIndex] += scale * (referenceReal * errorReal + referenceImaginary * errorImaginary)
            weightsImaginary[weightIndex] += scale * (referenceReal * errorImaginary
                - referenceImaginary * errorReal)

            clamp(weightIndex)
        }
    }

    /// Возвращает коэффициент под потолок, сохраняя его направление.
    private mutating func clamp(_ index: Int) {
        let magnitude = (weightsReal[index] * weightsReal[index]
            + weightsImaginary[index] * weightsImaginary[index]).squareRoot()
        guard magnitude > Self.maximumGain else { return }

        let scale = Self.maximumGain / magnitude
        weightsReal[index] *= scale
        weightsImaginary[index] *= scale
    }

    /// Мягкая маска на остаток: добивает то, что линейное вычитание оставило.
    ///
    /// Винеровская по форме: там, где остаток заметно громче ожидаемого следа эха, он проходит
    /// почти нетронутым (это голос человека), а там, где сравним с ним, — приглушается.
    private func residualMask(
        errorReal: Float,
        errorImaginary: Float,
        echoReal: Float,
        echoImaginary: Float
    ) -> Float {
        let errorEnergy = errorReal * errorReal + errorImaginary * errorImaginary
        let echoEnergy = echoReal * echoReal + echoImaginary * echoImaginary
        let residual = Self.residualShare * Self.residualShare * echoEnergy

        let mask = errorEnergy / (errorEnergy + residual + Float.leastNormalMagnitude)
        return max(mask, Self.residualFloor)
    }

    /// Кладёт очищенное значение в бин и в его зеркало.
    ///
    /// Зеркало заполняется сопряжённым значением, а не копией: спектр вещественного сигнала
    /// симметричен именно так, и нарушение этой симметрии превратило бы обратное преобразование
    /// в треск.
    private func write(bin: Int, real: inout [Float], imaginary: inout [Float], value: (Float, Float)) {
        real[bin] = value.0
        imaginary[bin] = value.1

        let mirror = real.count - bin
        guard mirror < real.count, mirror != bin else { return }
        real[mirror] = value.0
        imaginary[mirror] = -value.1
    }
}
