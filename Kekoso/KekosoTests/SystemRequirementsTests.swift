//
//  SystemRequirementsTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("Проверка системных требований")
struct SystemRequirementsTests {
    private let supportedOS = OperatingSystemVersion(majorVersion: 14, minorVersion: 4, patchVersion: 0)
    private let newerOS = OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0)
    private let olderOS = OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 0)
    /// Sonoma до 14.4 — граница, которую двигает запись системного звука: Core Audio process
    /// taps там ещё не годятся, и обещать работу на ней нельзя.
    private let sonomaBeforeTaps = OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
    private let sonomaJustBeforeTaps = OperatingSystemVersion(majorVersion: 14, minorVersion: 3, patchVersion: 9)

    @Test("Intel-архитектура даёт unsupportedArchitecture независимо от версии macOS")
    func intelIsUnsupportedArchitecture() {
        let result = SystemRequirements.evaluate(isARM64: false, osVersion: newerOS)
        #expect(result == .unsupportedArchitecture)
    }

    @Test("Apple Silicon на macOS ниже 14.4 даёт unsupportedOS")
    func oldOSIsUnsupported() {
        let result = SystemRequirements.evaluate(isARM64: true, osVersion: olderOS)
        #expect(result == .unsupportedOS)
    }

    @Test("Apple Silicon на macOS 14.4 и новее — поддерживается")
    func supportedConfiguration() {
        #expect(SystemRequirements.evaluate(isARM64: true, osVersion: supportedOS) == .supported)
        #expect(SystemRequirements.evaluate(isARM64: true, osVersion: newerOS) == .supported)
    }

    @Test("Sonoma до 14.4 не поддерживается — минорная часть версии значима, а не только major")
    func sonomaBelowTapsIsUnsupported() {
        #expect(SystemRequirements.evaluate(isARM64: true, osVersion: sonomaBeforeTaps) == .unsupportedOS)
        #expect(SystemRequirements.evaluate(isARM64: true, osVersion: sonomaJustBeforeTaps) == .unsupportedOS)
    }

    @Test("Текст про версию называет ту же цифру, что минимальная версия в коде")
    func explanationNamesTheSameVersion() throws {
        let explanation = try #require(SystemSupport.unsupportedOS.userExplanation)
        let minimum = SystemRequirements.minimumOSVersion
        #expect(explanation.contains("\(minimum.majorVersion).\(minimum.minorVersion)"))
    }

    @Test("Неподдерживаемая архитектура важнее версии ОС при обеих проблемах")
    func architectureCheckedBeforeOS() {
        let result = SystemRequirements.evaluate(isARM64: false, osVersion: olderOS)
        #expect(result == .unsupportedArchitecture)
    }

    @Test("Текст объяснения непустой и без технического жаргона про архитектуру")
    func explanationTextIsUserFriendly() throws {
        let architectureExplanation = try #require(SystemSupport.unsupportedArchitecture.userExplanation)
        #expect(!architectureExplanation.isEmpty)
        #expect(!architectureExplanation.lowercased().contains("arm64"))
        #expect(!architectureExplanation.lowercased().contains("x86"))
        #expect(!architectureExplanation.lowercased().contains("sysctl"))

        let osExplanation = try #require(SystemSupport.unsupportedOS.userExplanation)
        #expect(!osExplanation.isEmpty)
    }

    @Test("Для supported объяснения для пользователя нет")
    func supportedHasNoExplanation() {
        #expect(SystemSupport.supported.userExplanation == nil)
    }

    @Test("Определение архитектуры реального железа отвечает без падения")
    func currentSupportRunsOnRealHardware() {
        let support = SystemRequirements.currentSupport()
        #expect(support == .supported || support == .unsupportedArchitecture || support == .unsupportedOS)
    }

    @Test("Маркер синтетических событий определён ровно один раз и не нулевой")
    func syntheticEventMarkerIsDefinedOnce() {
        #expect(SyntheticEventMarker.value != 0)
        #expect(SyntheticEventMarker.value == 0x4B_45_4B_4F)
    }
}
