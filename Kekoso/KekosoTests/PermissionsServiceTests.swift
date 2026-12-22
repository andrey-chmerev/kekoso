//
//  PermissionsServiceTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation

@Suite("PermissionsService — чистая логика статусов разрешений")
struct PermissionsServiceTests {
    // MARK: - SettingsPanel URL

    @Test("URL панели микрофона ведёт в Privacy_Microphone")
    func microphonePanelURL() {
        #expect(SettingsPanel.microphone.url?.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    @Test("URL панели Accessibility ведёт в Privacy_Accessibility")
    func accessibilityPanelURL() {
        #expect(SettingsPanel.accessibility.url?.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    @Test("URL панелей микрофона и Accessibility различаются")
    func panelURLsDiffer() {
        #expect(SettingsPanel.microphone.url != SettingsPanel.accessibility.url)
    }

    // MARK: - isAccessibilityStepUnlocked — чистая функция от тройки статусов

    @Test("строка Accessibility разблокирована, только когда микрофон authorized")
    func accessibilityUnlockedOnlyWhenMicrophoneAuthorized() {
        let unlocked = PermissionsSnapshot(microphone: .authorized, accessibility: .denied, postEvent: .denied)
        #expect(PermissionsUnlockLogic.isAccessibilityStepUnlocked(unlocked) == true)
    }

    @Test("строка Accessibility заблокирована, пока микрофон notDetermined")
    func accessibilityLockedWhenMicrophoneNotDetermined() {
        let locked = PermissionsSnapshot(microphone: .notDetermined, accessibility: .denied, postEvent: .denied)
        #expect(PermissionsUnlockLogic.isAccessibilityStepUnlocked(locked) == false)
    }

    @Test("строка Accessibility заблокирована, если в микрофоне явно отказано")
    func accessibilityLockedWhenMicrophoneDenied() {
        let locked = PermissionsSnapshot(microphone: .denied, accessibility: .denied, postEvent: .denied)
        #expect(PermissionsUnlockLogic.isAccessibilityStepUnlocked(locked) == false)
    }

    @Test("статус самой Accessibility не влияет на её собственную разблокировку")
    func accessibilityOwnStatusDoesNotAffectUnlock() {
        // Разблокировка — это доступность строки для взаимодействия, а не факт того,
        // что разрешение уже выдано. Микрофон authorized разблокирует строку независимо
        // от того, выдана ли сама Accessibility.
        let stillUnlocked = PermissionsSnapshot(microphone: .authorized, accessibility: .authorized, postEvent: .denied)
        #expect(PermissionsUnlockLogic.isAccessibilityStepUnlocked(stillUnlocked) == true)
    }

    // MARK: - isDictationReady

    @Test("диктовка готова, только когда все три разрешения authorized")
    func dictationReadyRequiresAllThree() {
        let full = PermissionsSnapshot(microphone: .authorized, accessibility: .authorized, postEvent: .authorized)
        #expect(PermissionsUnlockLogic.isDictationReady(full) == true)
    }

    @Test("диктовка не готова без права отправлять события, даже если Accessibility выдан")
    func dictationNotReadyWithoutPostEventAccess() {
        // AXIsProcessTrusted() не проверяет право отправлять события — это отдельная запись TCC,
        // и её отсутствие должно держать диктовку неготовой, даже если Accessibility выдан.
        let missingPostEvent = PermissionsSnapshot(
            microphone: .authorized, accessibility: .authorized, postEvent: .denied
        )
        #expect(PermissionsUnlockLogic.isDictationReady(missingPostEvent) == false)
    }

    @Test("диктовка не готова без микрофона, даже если Accessibility и Post Event выданы")
    func dictationNotReadyWithoutMicrophone() {
        let missingMicrophone = PermissionsSnapshot(
            microphone: .denied, accessibility: .authorized, postEvent: .authorized
        )
        #expect(PermissionsUnlockLogic.isDictationReady(missingMicrophone) == false)
    }

    // MARK: - hasMicrophoneUsageDescription — предусловие перед запросом доступа

    @Test("предусловие true, когда ключ NSMicrophoneUsageDescription есть в Info.plist")
    func hasMicrophoneUsageDescriptionTrueWhenKeyPresent() {
        let info: [String: Any] = ["NSMicrophoneUsageDescription": "Kekoso needs the microphone."]
        #expect(PermissionsUnlockLogic.hasMicrophoneUsageDescription(infoDictionary: info) == true)
    }

    @Test("предусловие false, когда ключа NSMicrophoneUsageDescription нет в Info.plist")
    func hasMicrophoneUsageDescriptionFalseWhenKeyMissing() {
        let info: [String: Any] = ["CFBundleName": "Kekoso"]
        #expect(PermissionsUnlockLogic.hasMicrophoneUsageDescription(infoDictionary: info) == false)
    }

    @Test("предусловие false, когда Info.plist отсутствует целиком")
    func hasMicrophoneUsageDescriptionFalseWhenInfoDictionaryNil() {
        #expect(PermissionsUnlockLogic.hasMicrophoneUsageDescription(infoDictionary: nil) == false)
    }

    // MARK: - PermissionsSnapshot.allDenied — значение по умолчанию до первого refresh()

    @Test("allDenied описывает состояние до первого опроса системы")
    func allDeniedDefaultSnapshot() {
        let snapshot = PermissionsSnapshot.allDenied
        #expect(snapshot.microphone == .notDetermined)
        #expect(snapshot.accessibility == .denied)
        #expect(snapshot.postEvent == .denied)
        #expect(PermissionsUnlockLogic.isDictationReady(snapshot) == false)
        #expect(PermissionsUnlockLogic.isAccessibilityStepUnlocked(snapshot) == false)
    }
}
