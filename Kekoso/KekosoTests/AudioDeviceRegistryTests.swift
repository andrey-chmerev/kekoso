//
//  AudioDeviceRegistryTests.swift
//  KekosoTests
//

import CoreAudio
import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики выбора устройства ввода (`AudioDeviceLogic`, `AudioInputDevice`).
/// Живое железо (подключение AirPods, BlackHole) в юнит-тесте не воспроизвести, поэтому
/// `AudioDeviceRegistry.inputDevices()`, которая ходит в HAL, здесь не проверяется — только
/// чистые функции над готовыми списками устройств.
@Suite("Устройства ввода (AudioDeviceRegistry / AudioDeviceLogic)")
struct AudioDeviceRegistryTests {
    /// Набор устройств «как на реальной машине»: встроенный микрофон по умолчанию и
    /// подключённые AirPods.
    private var devices: [AudioInputDevice] {
        [
            AudioInputDevice(id: 51, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isDefault: true),
            AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false)
        ]
    }

    // MARK: - resolveSelection

    @Test("сохранённое устройство выбирается, когда оно есть в системе")
    func storedDeviceIsSelectedWhenPresent() {
        let selection = AudioDeviceLogic.resolveSelection(storedUID: "AirPods-Pro-1A2B", available: devices)

        #expect(selection?.uid == "AirPods-Pro-1A2B")
    }

    @Test("исчезнувшее устройство деградирует в системное по умолчанию, а не в ошибку")
    func vanishedDeviceFallsBackToDefault() {
        let selection = AudioDeviceLogic.resolveSelection(storedUID: "AirPods-Pro-1A2B", available: [devices[0]])

        #expect(selection?.uid == "BuiltInMicrophoneDevice", "AirPods в кейсе — это норма, а не отказ")
    }

    @Test("деградация не стирает сохранённый UID — она только про то, что показать сейчас")
    func degradationDoesNotClearStoredUID() {
        // resolveSelection — чистая функция без побочных эффектов на хранилище: сохранённый
        // UID передаётся снаружи и не меняется вызовом. Проверяем, что переданный storedUID
        // остаётся тем же значением при повторном вызове с тем же аргументом.
        let storedUID = "AirPods-Pro-1A2B"
        _ = AudioDeviceLogic.resolveSelection(storedUID: storedUID, available: [devices[0]])
        let secondCall = AudioDeviceLogic.resolveSelection(storedUID: storedUID, available: devices)

        #expect(secondCall?.uid == storedUID, "устройство должно снова выбраться, когда вернулось")
    }

    @Test("отсутствие сохранённого выбора означает системное устройство по умолчанию")
    func noStoredSelectionUsesSystemDefault() {
        let selection = AudioDeviceLogic.resolveSelection(storedUID: nil, available: devices)

        #expect(selection?.isDefault == true)
    }

    @Test("при пустом списке устройств выбирать нечего")
    func emptyDeviceListYieldsNoSelection() {
        #expect(AudioDeviceLogic.resolveSelection(storedUID: "AirPods-Pro-1A2B", available: []) == nil)
    }

    @Test("автовыбор пропускает виртуальное устройство по умолчанию в пользу физического")
    func autoSelectionSkipsVirtualDefaultInFavorOfPhysical() {
        let blackHoleAsDefault = AudioInputDevice(
            id: 99,
            uid: "BlackHole2ch",
            name: "BlackHole 2ch",
            isDefault: true,
            transportType: kAudioDeviceTransportTypeVirtual
        )
        let physicalMic = AudioInputDevice(
            id: 51,
            uid: "BuiltInMicrophoneDevice",
            name: "MacBook Pro Microphone",
            isDefault: false
        )

        let selection = AudioDeviceLogic.resolveSelection(
            storedUID: nil,
            available: [blackHoleAsDefault, physicalMic]
        )

        #expect(selection?.uid == "BuiltInMicrophoneDevice", "BlackHole системным входом быть не должен")
    }

    @Test("явно сохранённый выбор виртуального устройства уважается — это воля пользователя")
    func explicitStoredVirtualDeviceIsRespected() {
        let blackHole = AudioInputDevice(
            id: 99,
            uid: "BlackHole2ch",
            name: "BlackHole 2ch",
            isDefault: true,
            transportType: kAudioDeviceTransportTypeVirtual
        )
        let physicalMic = AudioInputDevice(
            id: 51,
            uid: "BuiltInMicrophoneDevice",
            name: "MacBook Pro Microphone",
            isDefault: false
        )

        let selection = AudioDeviceLogic.resolveSelection(
            storedUID: "BlackHole2ch",
            available: [blackHole, physicalMic]
        )

        #expect(selection?.uid == "BlackHole2ch", "явный выбор пользователя фильтром не ограничивается")
    }

    @Test("когда в системе только виртуальные устройства, автовыбор отказывается, а не берёт их")
    func onlyVirtualDevicesAvailableYieldsNoAutoSelection() {
        let blackHole = AudioInputDevice(
            id: 99,
            uid: "BlackHole2ch",
            name: "BlackHole 2ch",
            isDefault: true,
            transportType: kAudioDeviceTransportTypeVirtual
        )

        let selection = AudioDeviceLogic.resolveSelection(storedUID: nil, available: [blackHole])

        #expect(
            selection == nil,
            "R12: ни при первом запуске, ни как фолбэк — тихая запись loopback хуже честного отказа"
        )
    }

    // MARK: - systemDefault (деградация)

    @Test("системным устройством считается помеченное как default")
    func systemDefaultIsPicked() {
        let selection = AudioDeviceLogic.systemDefault(among: devices)

        #expect(selection?.uid == "BuiltInMicrophoneDevice")
    }

    @Test("без устройства по умолчанию берётся первое доступное, а не ничего")
    func firstDeviceIsUsedWhenNoDefaultMarked() {
        let withoutDefault = [
            AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false)
        ]

        #expect(AudioDeviceLogic.systemDefault(among: withoutDefault)?.id == 74, "пустое место читается как поломка")
    }

    // MARK: - CaptureDeviceResolver: путь автовыбора

    // Фильтр виртуальных устройств легко починить не там, где надо: первая попытка подключила
    // его к `systemDefault`, а прод ходил мимо — через `AVCaptureDevice.default(for:)`. Эти
    // тесты держат именно тот путь, по которому реально идёт захват.

    @Test("автовыбор резолвера не берёт виртуальное устройство, даже если оно системное по умолчанию")
    func resolverAutoSelectionSkipsVirtualDefault() {
        let blackHoleAsDefault = AudioInputDevice(
            id: 99,
            uid: "BlackHole2ch",
            name: "BlackHole 2ch",
            isDefault: true,
            transportType: kAudioDeviceTransportTypeVirtual
        )
        let physicalMic = AudioInputDevice(
            id: 51,
            uid: "BuiltInMicrophoneDevice",
            name: "MacBook Pro Microphone",
            isDefault: false
        )

        let uid = CaptureDeviceResolver.resolvedUID(
            forUID: nil,
            available: [blackHoleAsDefault, physicalMic]
        )

        #expect(uid == "BuiltInMicrophoneDevice", "R12: виртуальное не выбирается автоматически")
    }

    @Test("явный выбор виртуального устройства резолвер уважает")
    func resolverRespectsExplicitVirtualChoice() {
        let blackHole = AudioInputDevice(
            id: 99,
            uid: "BlackHole2ch",
            name: "BlackHole 2ch",
            isDefault: false,
            transportType: kAudioDeviceTransportTypeVirtual
        )
        let physicalMic = AudioInputDevice(
            id: 51,
            uid: "BuiltInMicrophoneDevice",
            name: "MacBook Pro Microphone",
            isDefault: true
        )

        let uid = CaptureDeviceResolver.resolvedUID(
            forUID: "BlackHole2ch",
            available: [blackHole, physicalMic]
        )

        #expect(uid == "BlackHole2ch", "выбрал руками — значит так и хотел")
    }

    @Test("исчезнувшее устройство резолвер деградирует на физическое, не на виртуальное")
    func resolverDegradesToPhysicalDevice() {
        let blackHoleAsDefault = AudioInputDevice(
            id: 99,
            uid: "BlackHole2ch",
            name: "BlackHole 2ch",
            isDefault: true,
            transportType: kAudioDeviceTransportTypeVirtual
        )
        let physicalMic = AudioInputDevice(
            id: 51,
            uid: "BuiltInMicrophoneDevice",
            name: "MacBook Pro Microphone",
            isDefault: false
        )

        let uid = CaptureDeviceResolver.resolvedUID(
            forUID: "AirPods-Pro-1A2B",
            available: [blackHoleAsDefault, physicalMic]
        )

        #expect(uid == "BuiltInMicrophoneDevice", "AirPods в кейсе не повод писать в BlackHole")
    }

    @Test("решать нечем — резолвер честно отдаёт nil, а не выдумывает устройство")
    func resolverReturnsNilWhenNothingAvailable() {
        #expect(CaptureDeviceResolver.resolvedUID(forUID: nil, available: []) == nil)
    }

    // MARK: - Последний рубеж AVFoundation (R12, REV-27, REV-43)
    //
    // `AVCaptureDevice.default(for:)` отдаёт системный вход как есть — включая BlackHole,
    // поставленный человеком системным входом. Это готовый обход фильтра виртуальных, поэтому
    // разрешён он ровно в одном случае: HAL промолчал и сведений о железе нет вообще. Пустой
    // ответ HAL таким случаем не является: HAL здесь авторитетнее AVFoundation (FB19024508 —
    // про промахи `AVCaptureDevice` при видимом в HAL устройстве, а не наоборот).

    @Test("HAL промолчал — системное умолчание AVFoundation разрешено")
    func systemFallbackAllowedWhenHalIsSilent() {
        #expect(CaptureDeviceResolver.shouldFallBackToSystemDefault(scan: .unavailable))
    }

    @Test("HAL ответил «входов нет» — это ответ, а не повод переспросить у AVFoundation")
    func systemFallbackForbiddenWhenHalAnswersEmpty() {
        #expect(
            !CaptureDeviceResolver.shouldFallBackToSystemDefault(scan: .answered([])),
            "переспрашивать менее надёжный источник до устраивающего ответа — так BlackHole и проезжал"
        )
    }

    @Test("HAL отдал только виртуальные — второй раз спрашивать у AVFoundation нельзя")
    func systemFallbackForbiddenWhenOnlyVirtualDevicesExist() {
        let blackHole = AudioInputDevice(
            id: 99,
            uid: "BlackHole2ch",
            name: "BlackHole 2ch",
            isDefault: true,
            transportType: kAudioDeviceTransportTypeVirtual
        )

        #expect(
            !CaptureDeviceResolver.shouldFallBackToSystemDefault(scan: .answered([blackHole])),
            "иначе фильтр виртуальных обходится через системное умолчание — R12 теряется молча"
        )
    }

    // MARK: - isVirtual / isEligibleForAutoSelection

    @Test("неизвестный транспорт (по умолчанию) считается физическим устройством")
    func unknownTransportIsTreatedAsPhysical() {
        let device = AudioInputDevice(
            id: 51,
            uid: "BuiltInMicrophoneDevice",
            name: "MacBook Pro Microphone",
            isDefault: true
        )

        #expect(device.isVirtual == false)
        #expect(AudioDeviceLogic.isEligibleForAutoSelection(device) == true)
    }

    @Test("виртуальный транспорт (BlackHole) отсекается автовыбором")
    func virtualTransportIsNotEligible() {
        let blackHole = AudioInputDevice(
            id: 99,
            uid: "BlackHole2ch",
            name: "BlackHole 2ch",
            isDefault: false,
            transportType: kAudioDeviceTransportTypeVirtual
        )

        #expect(blackHole.isVirtual == true)
        #expect(AudioDeviceLogic.isEligibleForAutoSelection(blackHole) == false)
    }

    @Test("агрегатное устройство отсекается автовыбором")
    func aggregateTransportIsNotEligible() {
        let aggregate = AudioInputDevice(
            id: 100,
            uid: "AggregateDevice",
            name: "Aggregate Device",
            isDefault: false,
            transportType: kAudioDeviceTransportTypeAggregate
        )

        #expect(aggregate.isVirtual == true)
        #expect(AudioDeviceLogic.isEligibleForAutoSelection(aggregate) == false)
    }

    @Test("авто-агрегатное устройство (Multi-Output через AirPlay) отсекается автовыбором")
    func autoAggregateTransportIsNotEligible() {
        let autoAggregate = AudioInputDevice(
            id: 101,
            uid: "AutoAggregateDevice",
            name: "Multi-Output Device",
            isDefault: false,
            transportType: kAudioDeviceTransportTypeAutoAggregate
        )

        #expect(autoAggregate.isVirtual == true)
        #expect(AudioDeviceLogic.isEligibleForAutoSelection(autoAggregate) == false)
    }

    @Test("USB-микрофон — физическое устройство и годится для автовыбора")
    func usbTransportIsEligible() {
        let usbMic = AudioInputDevice(
            id: 102,
            uid: "USBMicrophone",
            name: "USB Microphone",
            isDefault: false,
            transportType: kAudioDeviceTransportTypeUSB
        )

        #expect(usbMic.isVirtual == false)
        #expect(AudioDeviceLogic.isEligibleForAutoSelection(usbMic) == true)
    }
}
