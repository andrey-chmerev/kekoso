//
//  WaveformLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Волна рисуется по децибелам, а не по линейному пику: речь обычной громкости обязана давать
/// заметный размах, а тишина — ровную линию.
@Suite("Шкала волны (WaveformLogic)")
struct WaveformLogicTests {
    @Test("тишина и цифровой ноль — ровная линия, полный уровень — весь размах")
    func edgesMapToZeroAndOne() {
        #expect(WaveformLogic.displayLevel(peak: 0) == 0)
        #expect(WaveformLogic.displayLevel(peak: 1) == 1)
        #expect(WaveformLogic.displayLevel(peak: -0.5) == 0, "отрицательный пик — ошибка источника, не размах")
        #expect(WaveformLogic.displayLevel(peak: 3) == 1, "перегруз не выше полного размаха")
    }

    /// Пик 0,1 (−20 дБ) — обычная речь у микрофона: на линейной шкале это была бы десятая часть
    /// высоты, на децибельной — больше половины.
    @Test("обычная речь (−20 дБ) даёт больше половины размаха")
    func ordinarySpeechIsClearlyVisible() {
        let level = WaveformLogic.displayLevel(peak: 0.1)
        #expect(level > 0.55 && level < 0.65)
    }

    @Test("шум комнаты ниже −50 дБ не раскачивает волну")
    func roomNoiseStaysFlat() {
        #expect(WaveformLogic.displayLevel(peak: 0.002) == 0)
    }

    @Test("шкала монотонна: громче — выше")
    func scaleIsMonotonic() {
        let peaks: [Float] = [0.005, 0.01, 0.05, 0.1, 0.3, 0.6, 1]
        let levels = peaks.map(WaveformLogic.displayLevel(peak:))
        #expect(levels == levels.sorted())
        #expect(Set(levels).count == levels.count)
    }
}
