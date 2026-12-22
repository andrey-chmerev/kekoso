//
//  DebounceWindowTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты общего механизма дебаунса (`DebounceWindow`), на котором стоят оба наблюдателя
/// аудио-слоя: схлопывание уведомлений HAL (`AudioDeviceWatcherLogic`) и схлопывание кликов
/// по списку устройств (`InputSelectionLogic`). Правило одно, окна у них разные — и то, что
/// разные окна не мешают друг другу, здесь проверяется отдельно.
@Suite("Окно дебаунса (DebounceWindow)")
struct DebounceWindowTests {
    private let window = DebounceWindow(interval: 0.3)

    // MARK: - shouldCoalesce

    @Test("событие сразу вслед за предыдущим схлопывается")
    func coalescesImmediateRepeat() {
        #expect(window.shouldCoalesce(elapsedSincePrevious: 0))
    }

    @Test("событие внутри окна схлопывается")
    func coalescesInsideWindow() {
        #expect(window.shouldCoalesce(elapsedSincePrevious: 0.29))
    }

    @Test("событие ровно на границе окна уже не схлопывается")
    func doesNotCoalesceExactlyAtBoundary() {
        #expect(!window.shouldCoalesce(elapsedSincePrevious: 0.3))
    }

    @Test("бесконечный интервал — первое событие серии — не схлопывается")
    func doesNotCoalesceInfinity() {
        #expect(!window.shouldCoalesce(elapsedSincePrevious: .infinity))
    }

    @Test("отрицательный интервал не считается совпадением")
    func doesNotCoalesceNegativeElapsed() {
        // Отрицательное значение означает сбой измерения времени, а не «пришло раньше
        // предыдущего»: схлопывать по нему — значит молча проглотить событие.
        #expect(!window.shouldCoalesce(elapsedSincePrevious: -0.01))
    }

    @Test("окна с разными интервалами независимы — общий механизм, но не общее значение")
    func windowsWithDifferentIntervalsDecideIndependently() {
        // Это и есть причина, по которой у механизма есть параметр: 350 мс — внутри окна
        // наблюдателя за устройствами (400 мс) и уже вне окна выбора устройства (300 мс).
        let selection = DebounceWindow(interval: 0.3)
        let watcher = DebounceWindow(interval: 0.4)

        #expect(!selection.shouldCoalesce(elapsedSincePrevious: 0.35))
        #expect(watcher.shouldCoalesce(elapsedSincePrevious: 0.35))
    }

    // MARK: - secondsElapsed

    @Test("secondsElapsed считает разницу в секундах")
    func secondsElapsedComputesDifference() {
        let start = DispatchTime(uptimeNanoseconds: 1_000_000_000)
        let end = DispatchTime(uptimeNanoseconds: 1_250_000_000)

        #expect(DebounceWindow.secondsElapsed(from: start, to: end) == 0.25)
    }

    @Test("без предыдущего события интервал бесконечен")
    func secondsElapsedWithoutPreviousEventIsInfinite() {
        let end = DispatchTime(uptimeNanoseconds: 1_000_000_000)

        #expect(DebounceWindow.secondsElapsed(from: nil, to: end) == .infinity)
    }

    @Test("время, идущее вспять, даёт бесконечность, а не отрицательную разницу")
    func secondsElapsedGuardsAgainstBackwardsTime() {
        // Вычитание беззнаковых наносекунд в обратном порядке — это переполнение и падение,
        // поэтому такой случай отсекается до вычитания.
        let start = DispatchTime(uptimeNanoseconds: 2_000_000_000)
        let end = DispatchTime(uptimeNanoseconds: 1_000_000_000)

        #expect(DebounceWindow.secondsElapsed(from: start, to: end) == .infinity)
    }
}
