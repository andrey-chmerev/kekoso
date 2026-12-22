//
//  AudioDeviceRegistry.swift
//  Kekoso
//

import CoreAudio
import Foundation

/// Устройство ввода звука.
///
/// Идентификаторов два, и путать их нельзя. `id` — это `AudioDeviceID`, номер, который
/// CoreAudio выдаёт устройству на время его присутствия в системе: переподключение тех же
/// AirPods запросто меняет его. `uid` стабилен между запусками и переподключениями — именно
/// он сохраняется в настройках, а `id` каждый раз резолвится заново.
nonisolated struct AudioInputDevice: Identifiable, Equatable {
    /// Номер устройства в CoreAudio. Живёт до переподключения.
    let id: AudioDeviceID

    /// Стабильный идентификатор — то, что хранится в настройках.
    let uid: String

    /// Имя для показа пользователю.
    let name: String

    /// Является ли устройство системным по умолчанию.
    let isDefault: Bool

    /// Тип транспорта из `kAudioDevicePropertyTransportType` — 'virt', 'grup', 'fgrp' и т. д.
    ///
    /// Значение по умолчанию 0 (неизвестный транспорт) сохраняет совместимость со всеми
    /// местами, где устройство создаётся вручную (тесты, превью) и транспорт не важен —
    /// такое устройство считается физическим, а не отсеивается как виртуальное.
    var transportType: UInt32 = 0

    /// Виртуальное или агрегатное устройство — то, что программа создаёт сама, а не то,
    /// что подключено к железу. Автовыбор не должен на них попадать: BlackHole или
    /// Multi-Output Device вместо микрофона запишет тишину, и пользователь не поймёт почему.
    var isVirtual: Bool {
        transportType == kAudioDeviceTransportTypeVirtual
            || transportType == kAudioDeviceTransportTypeAggregate
            || transportType == kAudioDeviceTransportTypeAutoAggregate
    }
}

/// Чем закончилась смена устройства ввода во время записи.
///
/// Третьего исхода нет намеренно: молчаливая остановка записи запрещена явным требованием
/// (AC13). Пользователь либо продолжает говорить, либо узнаёт, что запись завершена.
nonisolated enum DeviceChangeOutcome: Equatable {
    /// Запись продолжена на новом устройстве, накопленное аудио сохранено.
    case resumed(deviceName: String?)

    /// Запись завершена: движок не удалось поднять. Накопленное аудио сохранено и будет
    /// отдано из `stop()`.
    case failed(reason: String)
}

/// Чем закончился обход HAL (REV-43).
///
/// Разница между «HAL ответил, входов нет» и «HAL не ответил» — не педантизм: в первом случае
/// это ответ, во втором сведений нет вовсе, и решения на этих двух исходах принимаются разные
/// (`CaptureDeviceResolver.shouldFallBackToSystemDefault`). Пока оба схлопывались в пустой
/// массив, различить их было нечем.
nonisolated enum InputDeviceScan: Equatable {
    /// HAL ответил. Список может быть пустым — это тоже ответ: входов в системе нет.
    case answered([AudioInputDevice])

    /// HAL не ответил: запрос к `AudioObjectGetPropertyData` вернул ошибку. Бывает, в том числе,
    /// в окне перезапуска coreaudiod (`kAudioHardwarePropertyServiceRestarted`).
    case unavailable
}

/// Перечисление устройств ввода через CoreAudio.
///
/// Захват живёт на `AVCaptureSession`, но список устройств строится не её средствами:
/// `AVCaptureDevice.DiscoverySession` перечислить входы умеет, а вот сказать, какой из них
/// системный по умолчанию и какой транспорт у устройства, — нет. Без первого не показать
/// «System default (имя)», без второго не отличить BlackHole от микрофона (R12). Оба свойства
/// есть только в HAL, поэтому список идёт оттуда, а найденный UID уже резолвится в
/// `AVCaptureDevice(uniqueID:)`.
nonisolated enum AudioDeviceRegistry {
    /// Все устройства ввода в системе, с отметкой системного по умолчанию.
    ///
    /// Сбой HAL здесь неотличим от отсутствия устройств — обоим соответствует пустой массив.
    /// Там, где разница важна, зовите `scanInputDevices()`.
    static func inputDevices() -> [AudioInputDevice] {
        guard case .answered(let devices) = scanInputDevices() else { return [] }
        return devices
    }

    /// То же перечисление, но с сохранённой разницей между пустым ответом и молчанием HAL.
    static func scanInputDevices() -> InputDeviceScan {
        guard let deviceIDs = allDeviceIDs() else { return .unavailable }
        let defaultID = defaultInputDeviceID()
        return .answered(deviceIDs.compactMap { deviceID in
            guard hasInputChannels(deviceID),
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, for: deviceID) else {
                return nil
            }
            let name = stringProperty(kAudioObjectPropertyName, for: deviceID) ?? uid
            let transportType = uint32Property(kAudioDevicePropertyTransportType, for: deviceID) ?? 0
            return AudioInputDevice(
                id: deviceID,
                uid: uid,
                name: name,
                isDefault: deviceID == defaultID,
                transportType: transportType
            )
        })
    }

    /// Номер системного устройства ввода по умолчанию.
    static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    // MARK: - HAL

    /// `nil` — HAL не ответил; пустой массив — ответил, устройств нет (REV-43).
    private static func allDeviceIDs() -> [AudioDeviceID]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr else {
            return nil
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        guard count > 0 else { return [] }

        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return nil
        }
        return deviceIDs
    }

    /// Есть ли у устройства хоть один входной канал. Именно этим устройство ввода отличается
    /// от устройства вывода: отдельного признака в HAL нет.
    private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr, dataSize > 0 else {
            return false
        }

        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { storage.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, storage) == noErr else {
            return false
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.contains { $0.mNumberChannels > 0 }
    }

    private static func stringProperty(
        _ selector: AudioObjectPropertySelector,
        for deviceID: AudioDeviceID
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    private static func uint32Property(
        _ selector: AudioObjectPropertySelector,
        for deviceID: AudioDeviceID
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value)
        guard status == noErr else { return nil }
        return value
    }
}

/// Чистые решения слоя устройств: какое устройство брать и что делать, когда движок упал
/// посреди записи. Вынесены отдельно, потому что проверять их на живом железе невозможно —
/// подключение AirPods в тесте не воспроизвести.
nonisolated enum AudioDeviceLogic {
    /// Сколько раз пытаться поднять движок после смены конфигурации.
    static let maxRestartAttempts = 6

    /// Пауза перед попыткой. К моменту уведомления система уже остановила и
    /// деинициализировала движок, и новому устройству нужно время встать в строй.
    static let restartDelay: TimeInterval = 0.15

    /// Устройство для автоматического выбора — когда пользователь ничего сам не выбирал.
    /// Отдаётся как запись HAL; в живое устройство захвата её превращает
    /// `CaptureDeviceResolver` через `AVCaptureDevice(uniqueID:)`.
    ///
    /// Выбор среди устройств, годных для автовыбора (`isEligibleForAutoSelection`): сначала
    /// физическое, помеченное системным по умолчанию, затем любое физическое. Если физических
    /// нет вовсе — `nil`, и это осознанный ответ, а не недосмотр (R12, REV-27).
    ///
    /// Раньше здесь стоял откат на `available.first` под девизом «писать хоть с чего-то лучше,
    /// чем не писать ни с чего». Утешение ложное: «хоть что-то» в этой ситуации — loopback,
    /// куда попадёт системный звук, а не голос человека. Тихая запись не того источника для
    /// приложения диктовки хуже честного отказа, после которого человек может выбрать
    /// виртуальное устройство сам — явный выбор этим фильтром не ограничивается.
    static func systemDefault(among available: [AudioInputDevice]) -> AudioInputDevice? {
        let eligible = available.filter(isEligibleForAutoSelection)
        return eligible.first { $0.isDefault } ?? eligible.first
    }

    /// Какое устройство использовать при заданной сохранённой настройке.
    ///
    /// Сохранённое устройство, которого больше нет в системе, деградирует в системное по
    /// умолчанию, а не превращается в ошибку: AirPods в кейсе — это норма, а не отказ, и
    /// пользователь, нажавший хоткей, должен получить запись, а не диагноз. Сохранённый UID
    /// при этом не стирается — деградация временная, устройство может вернуться.
    ///
    /// Явно сохранённый выбор фильтру `isEligibleForAutoSelection` не подчиняется намеренно:
    /// если пользователь сам выбрал в списке виртуальное устройство (BlackHole для дубляжа
    /// звонков и т. п.) — это его прямая воля, и её нужно уважать. Фильтр виртуальных нужен
    /// только на автоматическом пути, в `systemDefault`.
    static func resolveSelection(storedUID: String?, available: [AudioInputDevice]) -> AudioInputDevice? {
        if let storedUID, let stored = available.first(where: { $0.uid == storedUID }) {
            return stored
        }
        return systemDefault(among: available)
    }

    /// Годится ли устройство для автоматического выбора (когда пользователь ничего явно не
    /// выбирал).
    ///
    /// Виртуальные и агрегатные устройства (BlackHole, Multi-Output Device и подобные)
    /// отсекаются: автовыбор на них молча запишет тишину или чужой звук вместо голоса
    /// пользователя, и это выглядит как поломка, а не как выбор. Явный выбор пользователем
    /// такого устройства этой функцией не ограничивается — она только про автовыбор.
    static func isEligibleForAutoSelection(_ device: AudioInputDevice) -> Bool {
        !device.isVirtual
    }

    /// Стоит ли пытаться поднять движок ещё раз.
    static func shouldRetry(attemptsSoFar: Int) -> Bool {
        attemptsSoFar < maxRestartAttempts
    }

    /// Исход, когда попытки исчерпаны. Отдельной функцией, чтобы текст, который увидит
    /// пользователь, был один и тот же во всех ветках и проверялся тестом.
    static func exhaustedOutcome() -> DeviceChangeOutcome {
        .failed(reason: Localized.text("""
            The audio input device changed and recording could not resume. \
            Your speech so far was kept.
            """))
    }
}
