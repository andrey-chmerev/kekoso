//
//  ModelScoreLogic.swift
//  Kekoso
//

import Foundation

/// Чистые правила перевода измеренных чисел (WER %, RTFx) в шкалу 1–5 и в подпись для карточки.
///
/// Шкала не хранится в каталоге, а вычисляется из `ModelMetric` — субъективная «оценка на
/// глаз» тем самым исключена (R4). Модель без снятого замера не публикует шкалу вовсе:
/// `qualityScore(for:)`/`speedScore(for:)` возвращают `0` для `nil`-метрики, а тексты —
/// `notMeasuredText`, без единой точки и без единого числа (R5). Границы корзин — черновик
/// research.md «Option A: шкала 1–5» — здесь зафиксированы окончательно.
nonisolated enum ModelScoreLogic {
    /// Заглушка вместо шкалы и подписи, когда замер не снят (R5).
    static var notMeasuredText: String { Localized.text("not measured") }

    /// Шкала качества по WER%: `<2→5, <3→4, <4→3, <6→2, иначе 1`.
    ///
    /// Границы стоят так плотно, потому что весь каталог измеряется одним и тем же испытанием —
    /// WER на LibriSpeech test-clean (см. шапку `ModelCatalogue`). На нём современные модели
    /// укладываются в 2–4%, и прежние границы (`<5→5`) выдали бы пять точек всем пяти записям
    /// разом: колонка, где у каждого пятёрка, не помогает выбрать модель, а делает вид, что
    /// выбора нет. Числа справа от точек при этом никуда не делись — человек, которому важна
    /// разница между 1.96% и 3.95%, читает её как есть.
    static func qualityScore(werPercent: Double) -> Int {
        switch werPercent {
        case ..<2: return 5
        case ..<3: return 4
        case ..<4: return 3
        case ..<6: return 2
        default: return 1
        }
    }

    /// Шкала скорости по RTFx: `≥100→5, ≥40→4, ≥15→3, ≥5→2, иначе 1`.
    static func speedScore(rtfx: Double) -> Int {
        switch rtfx {
        case 100...: return 5
        case 40..<100: return 4
        case 15..<40: return 3
        case 5..<15: return 2
        default: return 1
        }
    }

    /// Шкала качества для строки каталога: `0`, если замер не снят — строка не рисует точки (R5).
    static func qualityScore(for metric: ModelMetric?) -> Int {
        guard let metric else { return 0 }
        return qualityScore(werPercent: metric.value)
    }

    /// Шкала скорости для строки каталога: `0`, если замер не снят — строка не рисует точки (R5).
    static func speedScore(for metric: ModelMetric?) -> Int {
        guard let metric else { return 0 }
        return speedScore(rtfx: metric.value)
    }

    /// Подпись шкалы качества, например «WER 7.2% · FLEURS ru», или `notMeasuredText`.
    static func qualityText(_ metric: ModelMetric?) -> String {
        guard let metric else { return notMeasuredText }
        return Localized.text("WER \(formatted(metric.value))% · \(metric.context)")
    }

    /// Подпись шкалы скорости, например «≈210× faster than real time · M4 Pro», или `notMeasuredText`.
    static func speedText(_ metric: ModelMetric?) -> String {
        guard let metric else { return notMeasuredText }
        return Localized.text("≈\(formatted(metric.value))× faster than real time · \(metric.context)")
    }

    /// Число без хвостовых нулей: `7.2`, а не `7.200000`; `210`, а не `210.0`.
    private static func formatted(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") {
            text.removeLast()
        }
        if text.hasSuffix(".") {
            text.removeLast()
        }
        return text
    }
}
