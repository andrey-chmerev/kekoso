import CoreAudio
import Testing
@testable import Kekoso

@Suite("Освобождение ресурсов Core Audio")
struct ProcessTapResourcesTests {
    @Test("При отказе удалить агрегат старый идентификатор остаётся для повтора")
    func retriesTheSameAggregateBeforeRemovingTap() {
        var resources = ProcessTapResources(tapID: 11, aggregateID: 22)
        var destroyed: [AudioObjectID] = []

        let first = resources.releaseAggregate(destroy: { device in
            destroyed.append(device)
            return kAudioHardwareUnspecifiedError
        })
        #expect(!first)
        #expect(resources.aggregateID == 22)

        let prematureTapRemoval = resources.releaseTap { tap in
            destroyed.append(tap)
            return noErr
        }
        #expect(!prematureTapRemoval)
        #expect(destroyed == [22])

        let second = resources.releaseAggregate(destroy: { device in
            destroyed.append(device)
            return noErr
        })
        let tapReleased = resources.releaseTap { tap in
            destroyed.append(tap)
            return noErr
        }
        #expect(second && tapReleased)
        #expect(destroyed == [22, 22, 11])
        #expect(resources.tapID == kAudioObjectUnknown)
        #expect(resources.aggregateID == kAudioObjectUnknown)
    }

    @Test("Отказ удалить IOProc сохраняет его до следующей попытки очистки")
    func retainsRejectedIOProcForRetry() {
        let ioProc: AudioDeviceIOProcID = { _, _, _, _, _, _, _ in noErr }
        var resources = ProcessTapResources(tapID: 11, aggregateID: 22, ioProcID: ioProc)
        var calls: [String] = []
        func result(_ step: String, _ status: OSStatus) -> OSStatus {
            calls.append(step)
            return status
        }
        let first = resources.releaseAggregate(
            stopIO: { _, _ in result("stop", kAudioHardwareUnspecifiedError) },
            destroyIO: { _, _ in result("io", kAudioHardwareUnspecifiedError) },
            destroy: { _ in result("aggregate", kAudioHardwareUnspecifiedError) }
        )
        #expect(!first)
        #expect(resources.ioProcID != nil)

        let second = resources.releaseAggregate(
            stopIO: { _, _ in result("stop", kAudioHardwareNotRunningError) },
            destroyIO: { _, _ in result("io", noErr) },
            destroy: { _ in result("aggregate", kAudioHardwareBadDeviceError) }
        )
        #expect(second)
        #expect(calls == ["stop", "io", "aggregate", "stop", "io", "aggregate"])
        #expect(resources.ioProcID == nil)
        #expect(resources.aggregateID == kAudioObjectUnknown)
        #expect(resources.tapID == 11)
    }

    @Test("После частичного запуска тап удаляется повторно, если первая очистка не удалась")
    func retriesTapFromPartialStartup() {
        var resources = ProcessTapResources(tapID: 11)
        let first = resources.releaseTap { tap in
            #expect(tap == 11)
            return kAudioHardwareUnspecifiedError
        }
        #expect(!first)
        #expect(resources.tapID == 11)

        let second = resources.releaseTap { tap in
            #expect(tap == 11)
            return kAudioHardwareBadObjectError
        }
        #expect(second)
        #expect(resources.tapID == kAudioObjectUnknown)
    }
}
