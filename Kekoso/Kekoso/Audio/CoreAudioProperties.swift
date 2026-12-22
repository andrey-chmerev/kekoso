//
//  CoreAudioProperties.swift
//  Kekoso
//

import AudioToolbox
import CoreAudio
import Foundation

/// Опрос свойств Core Audio HAL: устройства по умолчанию, их UID и число каналов.
///
/// Отдельно от `ProcessTapRecorder` потому, что это самостоятельная тема — тонкие обёртки над
/// `AudioObjectGetPropertyData`, которые не знают ни про запись созвона, ни про тапы. В самом
/// рекордере они занимали треть тела класса и мешали читать то, ради чего он существует.
///
/// Все методы отвечают `nil`/`0` вместо ошибки: отсутствующее устройство — обычное состояние
/// системы (наушники в чехле, микрофон отключён), а не исключительная ситуация.
nonisolated enum CoreAudioProperties {
    /// `kAudioObjectUnknown` в типе, которым оперирует остальной код: сравнивать с сырой
    /// константой в пяти местах — верный способ однажды сравнить не с тем.
    static let unknownObject = AudioObjectID(kAudioObjectUnknown)

    /// UID устройства вывода по умолчанию — то, что человек слышит прямо сейчас.
    static func defaultOutputDeviceUID() throws -> String {
        guard let deviceID = objectID(for: kAudioHardwarePropertyDefaultOutputDevice),
              let uid = deviceUID(of: deviceID) else {
            throw SystemAudioCaptureError.outputDeviceUnavailable
        }
        return uid
    }

    /// UID устройства входа по умолчанию. `nil` — микрофона в системе нет вовсе; это не ошибка:
    /// запись только системного звука имеет смысл сама по себе.
    static func defaultInputDeviceUID() -> String? {
        objectID(for: kAudioHardwarePropertyDefaultInputDevice).flatMap { deviceUID(of: $0) }
    }

    static func objectID(for selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = unknownObject
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != unknownObject else { return nil }
        return deviceID
    }

    static func deviceUID(of deviceID: AudioObjectID) -> String? {
        stringProperty(kAudioDevicePropertyDeviceUID, of: deviceID)
    }

    static func tapUID(of tapID: AudioObjectID) -> String? {
        stringProperty(kAudioTapPropertyUID, of: tapID)
    }

    static func stringProperty(_ selector: AudioObjectPropertySelector, of objectID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // Через непрозрачный указатель, а не `&value` на переменной типа `CFString`: брать
        // сырой указатель на переменную, хранящую ссылку на объект, компилятор справедливо
        // считает подозрительным. В памяти лежит ровно то же — указатель на CFStringRef, —
        // но теперь это видно и типу.
        var raw: UnsafeMutableRawPointer?
        var size = UInt32(MemoryLayout<UnsafeMutableRawPointer?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &raw)
        guard status == noErr, let raw else { return nil }

        // CoreAudio отдаёт строку с уже сделанным retain — владение переходит к нам.
        return Unmanaged<CFString>.fromOpaque(raw).takeRetainedValue() as String
    }

    /// Сколько входных каналов у устройства с этим UID. Ноль — устройства нет или входа у него
    /// нет; для агрегата это означает «микрофон не подключаем».
    static func channelCount(ofDeviceWithUID uid: String) -> Int {
        guard let deviceID = deviceID(forUID: uid) else { return 0 }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }

        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, buffer) == noErr else { return 0 }

        let list = UnsafeMutableAudioBufferListPointer(buffer.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func deviceID(forUID uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = unknownObject
        var size = UInt32(MemoryLayout<AudioObjectID>.size)

        let cfUID = uid as CFString
        // Тот же приём, что в `stringProperty`: квалификатор — это указатель на CFStringRef,
        // и передавать его непрозрачным указателем честнее, чем брать адрес переменной с
        // объектной ссылкой. `passUnretained` — строка живёт до конца вызова, владение не
        // передаётся.
        var qualifier = Unmanaged.passUnretained(cfUID).toOpaque()
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<UnsafeMutableRawPointer>.size),
            &qualifier,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != unknownObject else { return nil }
        return deviceID
    }
}

nonisolated extension CoreAudioProperties {
    /// Частота, на которой агрегат **действительно** работает.
    ///
    /// Спрашивать обязательно, и спрашивать именно агрегат. Частота тапа
    /// (`kAudioTapPropertyFormat`) — это частота устройства вывода, а собранный агрегат живёт на
    /// своей: в него входит ещё и микрофон, и Core Audio выбирает общий такт сам. Расхождение не
    /// теоретическое — AirPods отдают вывод на 48 кГц, а свой микрофон на 24 кГц, и агрегат из
    /// них встаёт на 24 кГц. Полем 2026-08-29 это дало запись, ускоренную ровно вдвое: 29 секунд
    /// разговора легли в файл как 14,5, речь не распозналась ни на одной дорожке, а модель
    /// дописала на освободившуюся тишину выдуманные субтитры.
    ///
    /// `nil` — свойства нет или опрос не удался; звать в этом случае нечего, кроме формата тапа.
    static func nominalSampleRate(of deviceID: AudioObjectID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        guard status == noErr, rate > 0 else { return nil }
        return Double(rate)
    }

    /// Сколько каналов в каждом входном потоке устройства — по буферу на поток, в том же
    /// порядке, в каком они придут в колбэк ввода-вывода.
    ///
    /// Нужно, чтобы опознать дорожки не по счёту («первый буфер — тап»), а по тому, что́ агрегат
    /// на самом деле собрал: у микрофона и тапа обычно разное число каналов, и это единственный
    /// признак, который не зависит от порядка сборки.
    ///
    /// Пустой массив — конфигурацию узнать не удалось; тогда остаётся порядок из описания
    /// агрегата.
    static func inputChannelCounts(of deviceID: AudioObjectID) -> [Int] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }

        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, buffer) == noErr else { return [] }

        let list = UnsafeMutableAudioBufferListPointer(buffer.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }
}
