//
//  InputSelectionDebouncerTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты дебаунса применения выбора устройства (AC13) — не правила `InputSelectionLogic`
/// (оно проверяется отдельно), а самого цикла: сколько раз и с каким устройством сработает
/// применение на серии кликов. Живого `AVCaptureSession` здесь нет: применение подставное,
/// очередь — обычная сериальная, как и в тестах `SessionRecoveryCoordinator` рядом.
@Suite("Дебаунс выбора устройства (InputSelectionDebouncer)")
struct InputSelectionDebouncerTests {
    /// Собирает uid, с которыми сработало применение. `@unchecked Sendable` с блокировкой —
    /// пишут в него с очереди дебаунса, читает тест.
    private final class AppliedLog: @unchecked Sendable {
        private let lock = NSLock()
        private var uids: [String?] = []

        func record(_ uid: String?) {
            lock.lock()
            uids.append(uid)
            lock.unlock()
        }

        var recorded: [String?] {
            lock.lock()
            defer { lock.unlock() }
            return uids
        }
    }

    @Test("серия быстрых кликов применяется один раз и последним выбранным устройством")
    func rapidRequestsCollapseIntoSingleApplication() async {
        let debouncer = InputSelectionDebouncer()
        let queue = DispatchQueue(label: "app.kekoso.KekosoTests.selection.rapid")
        let log = AppliedLog()

        queue.sync {
            for uid in ["uid-a", "uid-b", "uid-c"] {
                debouncer.request(uid: uid, queue: queue) { log.record($0) }
            }
        }
        try? await Task.sleep(nanoseconds: UInt64((InputSelectionLogic.debounceInterval + 0.3) * 1_000_000_000))

        // Промежуточные клики не порождают собственных пересборок графа: дорогая часть —
        // пересборка `AVCaptureDeviceInput` — должна случиться ровно один раз и для того
        // устройства, на котором человек остановился.
        #expect(log.recorded == ["uid-c"])
    }

    @Test("клик спустя паузу заводит собственное применение, а не съедается предыдущим")
    func requestAfterWindowGetsItsOwnApplication() async {
        let debouncer = InputSelectionDebouncer()
        let queue = DispatchQueue(label: "app.kekoso.KekosoTests.selection.spaced")
        let log = AppliedLog()

        queue.sync { debouncer.request(uid: "uid-a", queue: queue) { log.record($0) } }
        try? await Task.sleep(nanoseconds: UInt64((InputSelectionLogic.debounceInterval + 0.3) * 1_000_000_000))
        queue.sync { debouncer.request(uid: "uid-b", queue: queue) { log.record($0) } }
        try? await Task.sleep(nanoseconds: UInt64((InputSelectionLogic.debounceInterval + 0.3) * 1_000_000_000))

        #expect(log.recorded == ["uid-a", "uid-b"])
    }

    @Test("возврат к системному умолчанию (nil) проходит через дебаунс так же, как явный выбор")
    func nilSelectionIsAppliedThroughDebounce() async {
        let debouncer = InputSelectionDebouncer()
        let queue = DispatchQueue(label: "app.kekoso.KekosoTests.selection.nil")
        let log = AppliedLog()

        queue.sync {
            debouncer.request(uid: "uid-a", queue: queue) { log.record($0) }
            debouncer.request(uid: nil, queue: queue) { log.record($0) }
        }
        try? await Task.sleep(nanoseconds: UInt64((InputSelectionLogic.debounceInterval + 0.3) * 1_000_000_000))

        #expect(log.recorded == [String?.none])
    }
}
