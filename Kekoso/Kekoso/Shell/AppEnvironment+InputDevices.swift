//
//  AppEnvironment+InputDevices.swift
//  Kekoso
//

import Foundation

/// Устройства ввода и сброс онбординга — тонкая обёртка сборки над `capture` и
/// `OnboardingFlow`, вынесенная из `AppEnvironment.swift` отдельным файлом.
extension AppEnvironment {
    /// Устройство, с которого идёт запись, — для раздела настроек.
    func currentInputDevice() -> AudioInputDevice? {
        capture.currentInputDevice()
    }

    /// Устройства ввода, доступные прямо сейчас, — источник для списка выбора в настройках
    /// и на экране онбординга.
    func availableInputDevices() -> [AudioInputDevice] {
        capture.availableInputDevices()
    }

    /// Применяет выбор устройства ввода из интерфейса: сохраняет UID в настройках (переживает
    /// перезапуск, см. `activateDictation()`) и сразу передаёт его в захват, чтобы следующая
    /// запись пошла с нового устройства без перезапуска приложения (AC7 — во время уже идущей
    /// записи выбор не подхватывается, `selectInputDevice(uid:)` это гарантирует сам).
    /// `nil` возвращает выбор к системному устройству по умолчанию.
    func selectInputDevice(uid: String?) throws {
        var current = preferences
        current.inputDeviceUID = uid
        try capture.selectInputDevice(uid: uid)
    }
}
