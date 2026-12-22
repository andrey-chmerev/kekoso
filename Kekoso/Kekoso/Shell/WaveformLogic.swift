//
//  WaveformLogic.swift
//  Kekoso
//

import Foundation

/// Чистое решение о том, какой высоты рисовать волну по пиковому уровню буфера.
///
/// `levelProvider` отдаёт линейный пик сэмплов (`AudioCaptureLogic.peakLevel`, 0…1), а слух и
/// индикаторы уровня живут в децибелах: обычная речь у микрофона даёт пики 0,05–0,2 — на
/// линейной шкале это 5–20 % высоты, и волна «дышала» только на крике. Здесь линейный пик
/// переводится в долю окна `floorDecibels…0 дБ`: тихая речь (−26 дБ) даёт половину размаха,
/// уверенная (−12 дБ) — три четверти, полный уровень — весь. Шум пустой комнаты (ниже
/// −50 дБ) остаётся ровной линией, чтобы волна не сообщала о звуке, которого нет.
nonisolated enum WaveformLogic {
    /// Нижняя граница окна отображения. −50 дБ — уровень, ниже которого встроенный микрофон
    /// MacBook отдаёт только шум комнаты: он не должен раскачивать волну.
    static let floorDecibels: Double = -50

    /// Доля высоты волны (0…1) для линейного пика `peak` (0…1).
    static func displayLevel(peak: Float) -> CGFloat {
        let clamped = Double(min(max(peak, 0), 1))
        guard clamped > 0 else { return 0 }
        let decibels = 20 * log10(clamped)
        let fraction = (decibels - floorDecibels) / -floorDecibels
        return CGFloat(min(max(fraction, 0), 1))
    }
}
