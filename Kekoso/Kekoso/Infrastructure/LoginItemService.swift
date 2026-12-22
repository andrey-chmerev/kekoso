//
//  LoginItemService.swift
//  Kekoso
//

import Foundation
import ServiceManagement

/// Запуск приложения при входе в систему — за протоколом, как и всё остальное, что трогает
/// систему (`UpdateChecking`, `PermissionsService`).
///
/// Наружу отдаётся не «настройка», а состояние системы: единственный источник правды —
/// сам macOS (`SMAppService.mainApp.status`), потому что человек может выключить автозапуск
/// в System Settings → General → Login Items мимо приложения, и вторая копия значения
/// в `AppPreferences` разъехалась бы с системой при первом же таком выключении (тот же довод,
/// по которому `UpdateChecking.automaticallyChecksForUpdates` живёт у апдейтера, а не
/// в настройках).
@MainActor
protocol LoginItemControlling: AnyObject {
    /// Зарегистрировано ли приложение как элемент входа прямо сейчас.
    var isEnabled: Bool { get }

    /// Включает или выключает автозапуск.
    ///
    /// - Throws: ошибку `SMAppService`. Бросает намеренно: регистрация — не «настройка,
    ///   которая всегда применяется», а операция, которую система вправе отклонить (сборка
    ///   без подписи, приложение вне `/Applications`, запрет политики), и человеку в этом
    ///   случае нужно сказать правду, а не молча вернуть переключатель обратно.
    func setEnabled(_ isEnabled: Bool) throws
}

/// Решения про автозапуск, отделённые от самого `SMAppService`.
///
/// `SMAppService.Status` — перечисление из пяти состояний, и вопрос «что показать
/// переключателем» на нём не так очевиден, как кажется: `.requiresApproval` означает, что
/// приложение зарегистрировано, но человек выключил его в System Settings, и показывать
/// такой переключатель включённым — врать. Решение живёт здесь, чтобы проверяться тестом
/// без единой живой регистрации в системе.
nonisolated enum LoginItemLogic {
    /// Считается ли статус «автозапуск работает».
    ///
    /// Только `.enabled`. `.requiresApproval` — зарегистрировано, но не одобрено человеком
    /// (значит, при следующем входе не запустится); `.notRegistered` и `.notFound` —
    /// не зарегистрировано вовсе.
    static func isEnabled(for status: SMAppService.Status) -> Bool {
        status == .enabled
    }

    /// Что сказать человеку, когда система отклонила регистрацию.
    ///
    /// Текст один на все ошибки намеренно: коды `SMAppService` описывают внутреннюю причину
    /// отказа («operation not permitted»), из которой человек всё равно не выведет, что ему
    /// делать. Действие же почти всегда одно и то же — открыть System Settings и разрешить
    /// Kekoso в Login Items либо перенести приложение в /Applications.
    static var failureExplanation: String {
        Localized.text("""
            macOS didn’t allow Kekoso to change this. Open System Settings → General → Login Items \
            and add Kekoso there, or move Kekoso to your Applications folder and try again.
            """)
    }
}

/// Реализация поверх `SMAppService.mainApp` — рекомендованный способ, начиная с macOS 13;
/// старый `SMLoginItemSetEnabled` требовал вложенного хелпер-приложения и объявлен устаревшим.
@MainActor
final class LoginItemService: LoginItemControlling {
    var isEnabled: Bool {
        LoginItemLogic.isEnabled(for: SMAppService.mainApp.status)
    }

    func setEnabled(_ isEnabled: Bool) throws {
        if isEnabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
