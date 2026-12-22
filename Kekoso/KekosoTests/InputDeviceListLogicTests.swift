//
//  InputDeviceListLogicTests.swift
//  KekosoTests
//

import CoreAudio
import Foundation
import Testing
@testable import Kekoso

/// Тесты представления списка устройств ввода (`InputDeviceListLogic`) — общей логики для
/// онбординга и настроек: заголовок «System default», разбивка на секции физические/виртуальные,
/// текст пустого состояния.
@Suite("Список устройств ввода (InputDeviceListLogic)")
struct InputDeviceListLogicTests {
    private var devices: [AudioInputDevice] {
        [
            AudioInputDevice(id: 51, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isDefault: true),
            AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false),
            AudioInputDevice(
                id: 99,
                uid: "BlackHole2ch",
                name: "BlackHole 2ch",
                isDefault: false,
                transportType: kAudioDeviceTransportTypeVirtual
            )
        ]
    }

    // MARK: - systemDefaultTitle (R3)

    @Test("заголовок System default показывает имя фактически разрешённого устройства")
    func systemDefaultTitleShowsResolvedName() {
        let title = InputDeviceListLogic.systemDefaultTitle(resolving: devices)

        #expect(title == "System default (MacBook Pro Microphone)")
    }

    @Test("без устройства по умолчанию берётся первое доступное — как и в AudioDeviceLogic")
    func systemDefaultTitleFallsBackToFirstAvailable() {
        let withoutDefault = [
            AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false)
        ]

        #expect(InputDeviceListLogic.systemDefaultTitle(resolving: withoutDefault) == "System default (AirPods Pro)")
    }

    @Test("при пустом списке устройств заголовок остаётся без имени в скобках")
    func systemDefaultTitleWithoutDevices() {
        #expect(InputDeviceListLogic.systemDefaultTitle(resolving: []) == "System default")
    }

    // MARK: - sections (R12, AC12)

    @Test("физические и виртуальные устройства разложены по разным секциям")
    func sectionsSplitPhysicalAndVirtual() {
        let sections = InputDeviceListLogic.sections(from: devices)

        #expect(sections.count == 2)
        #expect(sections[0].devices.map(\.uid) == ["BuiltInMicrophoneDevice", "AirPods-Pro-1A2B"])
        #expect(sections[1].devices.map(\.uid) == ["BlackHole2ch"])
    }

    @Test("пустая секция виртуальных устройств не возвращается")
    func emptyVirtualSectionIsOmitted() {
        let onlyPhysical = [
            AudioInputDevice(id: 51, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isDefault: true)
        ]

        let sections = InputDeviceListLogic.sections(from: onlyPhysical)

        #expect(sections.count == 1)
        #expect(sections[0].devices.map(\.uid) == ["BuiltInMicrophoneDevice"])
    }

    @Test("пустая секция физических устройств не возвращается")
    func emptyPhysicalSectionIsOmitted() {
        let onlyVirtual = [
            AudioInputDevice(
                id: 99,
                uid: "BlackHole2ch",
                name: "BlackHole 2ch",
                isDefault: false,
                transportType: kAudioDeviceTransportTypeVirtual
            )
        ]

        let sections = InputDeviceListLogic.sections(from: onlyVirtual)

        #expect(sections.count == 1)
        #expect(sections[0].devices.map(\.uid) == ["BlackHole2ch"])
    }

    @Test("пустой список устройств не возвращает ни одной секции")
    func noSectionsWhenNoDevices() {
        #expect(InputDeviceListLogic.sections(from: []).isEmpty)
    }

    @Test("неизвестный транспорт попадает в физическую секцию, а не теряется")
    func unknownTransportGoesToPhysicalSection() {
        let unknownTransport = [
            AudioInputDevice(id: 51, uid: "SomeDevice", name: "Some Device", isDefault: true)
        ]

        let sections = InputDeviceListLogic.sections(from: unknownTransport)

        #expect(sections.count == 1)
        #expect(sections[0].devices.map(\.uid) == ["SomeDevice"])
    }

    // MARK: - emptyStateText (AC11)

    @Test("текст пустого состояния объясняет отсутствие устройств, а не показывает пустой список")
    func emptyStateTextExplainsAbsence() {
        #expect(!InputDeviceListLogic.emptyStateText.isEmpty)
        #expect(InputDeviceListLogic.emptyStateText.contains("microphone")
            || InputDeviceListLogic.emptyStateText.contains("Microphone"))
    }
}
