import CoreAudio
import os

/// Ресурсы одной записи. Пока Core Audio не принял освобождение, идентификатор нужен для повтора.
nonisolated struct ProcessTapResources {
    private static let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "call-recording")

    var tapID = AudioObjectID(kAudioObjectUnknown)
    var aggregateID = AudioObjectID(kAudioObjectUnknown)
    var ioProcID: AudioDeviceIOProcID?

    mutating func releaseAggregate(
        stopIO: (AudioObjectID, AudioDeviceIOProcID?) -> OSStatus = AudioDeviceStop,
        destroyIO: (AudioObjectID, AudioDeviceIOProcID) -> OSStatus = AudioDeviceDestroyIOProcID,
        destroy: (AudioObjectID) -> OSStatus = AudioHardwareDestroyAggregateDevice
    ) -> Bool {
        let device = aggregateID
        guard device != kAudioObjectUnknown else { return true }

        if let ioProcID {
            let status = stopIO(device, ioProcID)
            if !Self.deviceReleased(status), status != kAudioHardwareNotRunningError {
                Self.logger.error("AudioDeviceStop (\(device)): OSStatus \(status)")
            }
            let destroyStatus = destroyIO(device, ioProcID)
            if Self.deviceReleased(destroyStatus) {
                self.ioProcID = nil
            } else {
                Self.logger.error("AudioDeviceDestroyIOProcID (\(device)): OSStatus \(destroyStatus)")
            }
        }

        let status = destroy(device)
        guard Self.deviceReleased(status) else {
            Self.logger.error("AudioHardwareDestroyAggregateDevice (\(device)): OSStatus \(status)")
            return false
        }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        ioProcID = nil
        return true
    }

    mutating func releaseTap(
        destroy: (AudioObjectID) -> OSStatus = AudioHardwareDestroyProcessTap
    ) -> Bool {
        guard aggregateID == kAudioObjectUnknown else { return false }
        let tap = tapID
        guard tap != kAudioObjectUnknown else { return true }
        let status = destroy(tap)
        guard status == noErr || status == kAudioHardwareBadObjectError else {
            Self.logger.error("AudioHardwareDestroyProcessTap (\(tap)): OSStatus \(status)")
            return false
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        return true
    }

    private static func deviceReleased(_ status: OSStatus) -> Bool {
        status == noErr || status == kAudioHardwareBadDeviceError || status == kAudioHardwareBadObjectError
    }
}
