//
//  SystemRequirements.swift
//  Kekoso
//

import Foundation

/// Результат проверки соответствия текущего компьютера минимальным требованиям Kekoso.
enum SystemSupport: Equatable {
    /// Apple Silicon и macOS не ниже минимально поддерживаемой версии.
    case supported

    /// Процессор не Apple Silicon (Intel или неизвестный — например, запуск под Rosetta
    /// на чужой архитектуре не меняет вывод, так как определение делается через sysctl).
    case unsupportedArchitecture

    /// Apple Silicon, но версия macOS ниже минимально поддерживаемой.
    case unsupportedOS

    /// Текст для пользователя, объясняющий, почему приложение не может работать,
    /// и что с этим делать. Без технического жаргона — не про ARM64 или sysctl,
    /// а про то, какой Mac и какая версия системы нужны.
    var userExplanation: String? {
        switch self {
        case .supported:
            return nil
        case .unsupportedArchitecture:
            return Localized.text("""
                Kekoso needs an Apple Silicon Mac (M1 or newer) to run its on-device speech \
                recognition. This computer isn't supported, so the app can't start.
                """)
        case .unsupportedOS:
            return Localized.text("""
                Kekoso needs macOS 14.4 or newer. Please update macOS in System Settings, \
                then open Kekoso again.
                """)
        }
    }
}

/// Проверка системных требований Kekoso: Apple Silicon и минимальная версия macOS.
///
/// Модель распознавания речи спроектирована под Neural Engine и на Intel либо не соберётся,
/// либо будет работать несопоставимо медленнее — поэтому Intel считается неподдерживаемой
/// конфигурацией, и приложение должно сказать об этом честно на старте, а не падать позже.
nonisolated enum SystemRequirements {
    /// Минимальная поддерживаемая версия macOS.
    ///
    /// **14.4, а не 14.0**: запись системного звука построена на Core Audio process taps
    /// (`AudioHardwareCreateProcessTap`), и на 14.0–14.3 приложение попадает в другую категорию
    /// TCC — разрешение на запись звука там ведёт себя иначе, а проверить его статус из кода
    /// нечем (research.md `call-recording`, Pitfalls P3, P5). Планка поднята сознательно:
    /// альтернативой был ScreenCaptureKit с разрешением «Запись экрана», которое противоречит
    /// обещанию продукта сильнее, чем потеря пользователей на трёх минорных версиях.
    ///
    /// Значение обязано совпадать с `MACOSX_DEPLOYMENT_TARGET` в проекте, с
    /// `RELEASE.requires` на сайте и с `sparkle:minimumSystemVersion` в appcast — иначе
    /// человек на 14.2 получит обновление, которое у него не запустится.
    static let minimumOSVersion = OperatingSystemVersion(majorVersion: 14, minorVersion: 4, patchVersion: 0)

    /// Определяет поддержку текущего компьютера, опрашивая реальное железо.
    ///
    /// Архитектура определяется через `sysctlbyname("hw.optional.arm64")`, а **не** через
    /// `#if arch(arm64)`: под Rosetta директива компилятора соврёт (бинарь скомпилирован
    /// под x86_64, но исполняется на Apple Silicon), тогда как sysctl всегда возвращает
    /// правду о физическом процессоре.
    static func currentSupport(
        processInfo: ProcessInfo = .processInfo
    ) -> SystemSupport {
        evaluate(isARM64: isRunningOnARM64(), osVersion: processInfo.operatingSystemVersion)
    }

    /// Чистая функция решения — не трогает железо, тестируется без реального Mac.
    static func evaluate(isARM64: Bool, osVersion: OperatingSystemVersion) -> SystemSupport {
        guard isARM64 else {
            return .unsupportedArchitecture
        }

        guard isVersion(osVersion, atLeast: minimumOSVersion) else {
            return .unsupportedOS
        }

        return .supported
    }

    /// Опрашивает физический процессор через sysctl. Возвращает `true` для Apple Silicon
    /// независимо от того, что бинарь исполняется нативно или под Rosetta.
    private static func isRunningOnARM64() -> Bool {
        var isARM64: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname("hw.optional.arm64", &isARM64, &size, nil, 0)
        return result == 0 && isARM64 == 1
    }

    private static func isVersion(_ version: OperatingSystemVersion, atLeast minimum: OperatingSystemVersion) -> Bool {
        if version.majorVersion != minimum.majorVersion {
            return version.majorVersion > minimum.majorVersion
        }
        if version.minorVersion != minimum.minorVersion {
            return version.minorVersion > minimum.minorVersion
        }
        return version.patchVersion >= minimum.patchVersion
    }
}
