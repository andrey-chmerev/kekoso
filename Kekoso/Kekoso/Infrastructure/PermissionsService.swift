//
//  PermissionsService.swift
//  Kekoso
//

import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import Foundation

/// Статус одного из трёх разрешений, которые нужны Kekoso для диктовки.
///
/// Микрофон различает `.notDetermined` (промпт ещё не показывался) и `.denied` — у AVFoundation
/// есть оба состояния. У Accessibility и Post Event система такого различия не даёт: `AXIsProcessTrusted()`
/// и `CGPreflightPostEventAccess()` возвращают только `Bool`, поэтому «ещё не спрашивали» и
/// «явно отказано» неразличимы и оба маппятся в `.denied`.
nonisolated enum PermissionStatus: Equatable {
    case notDetermined
    case denied
    case authorized
}

/// Тройка статусов трёх разрешений одним срезом — то, что видит экран онбординга/настроек
/// и то, от чего чистой функцией вычисляется, какие шаги разблокированы.
struct PermissionsSnapshot: Equatable {
    let microphone: PermissionStatus
    let accessibility: PermissionStatus
    let postEvent: PermissionStatus

    static let allDenied = PermissionsSnapshot(
        microphone: .notDetermined,
        accessibility: .denied,
        postEvent: .denied
    )
}

/// Панель System Settings, в которую ведёт кнопка при отказе в разрешении.
///
/// Микрофон и Accessibility — **разные** URL, хотя Post Event живёт в той же панели,
/// что Accessibility (это не отдельная UI-панель в System Settings, только отдельная
/// запись TCC под капотом).
enum SettingsPanel {
    case microphone
    case accessibility

    /// URL-схема `x-apple.systempreferences:`, открывающая нужную панель приватности.
    var url: URL? {
        switch self {
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }
}

/// Чистая логика того, какие шаги экрана разрешений разблокированы — вынесена отдельно
/// от системных вызовов, чтобы тестироваться без реального состояния TCC на машине.
nonisolated enum PermissionsUnlockLogic {
    /// Строка Accessibility на экране онбординга неактивна, пока не выдан микрофон —
    /// такой порядок шагов задан референсом продукта.
    static func isAccessibilityStepUnlocked(_ snapshot: PermissionsSnapshot) -> Bool {
        snapshot.microphone == .authorized
    }

    /// Диктовка целиком готова к работе, только когда выданы все три разрешения:
    /// без Accessibility и Post Event вставка текста в активное поле не сработает,
    /// даже если микрофон записывает звук.
    static func isDictationReady(_ snapshot: PermissionsSnapshot) -> Bool {
        snapshot.microphone == .authorized
            && snapshot.accessibility == .authorized
            && snapshot.postEvent == .authorized
    }

    /// Есть ли в Info.plist ключ `NSMicrophoneUsageDescription`. `AVCaptureDevice.requestAccess(for:)`
    /// без этого ключа бросает исключение вместо того, чтобы вернуть отказ — поэтому предусловие
    /// проверяется явно, а не полагается на то, что ключ всегда на месте.
    static func hasMicrophoneUsageDescription(infoDictionary: [String: Any]?) -> Bool {
        infoDictionary?["NSMicrophoneUsageDescription"] != nil
    }
}

/// Сервис доступа к трём системным разрешениям, которые нужны Kekoso для диктовки:
/// микрофон, доверие Accessibility и отдельное право отправлять синтетические события
/// (Post Event).
///
/// `AXIsProcessTrusted()` проверяет **только** доверие Accessibility и НЕ проверяет право
/// отправлять события — это другая запись TCC, хотя обе показываются в одной панели System
/// Settings. Пропуск проверки `CGPreflightPostEventAccess()` — вероятный источник багов
/// «вставка молча не работает», которые встречаются у конкурентов.
///
/// Статусы не обновляются колбэком — система его не даёт. Экран должен вызывать `refresh()`
/// при возврате фокуса приложения (`NSApplication.didBecomeActiveNotification`): пользователь
/// уходит в System Settings, переключает тумблер и возвращается в Kekoso без перезапуска.
@MainActor
final class PermissionsService: ObservableObject {
    @Published private(set) var microphoneStatus: PermissionStatus = .notDetermined
    @Published private(set) var accessibilityStatus: PermissionStatus = .denied
    @Published private(set) var postEventStatus: PermissionStatus = .denied

    private let bundle: Bundle

    /// Текущая тройка статусов одним срезом — удобно передавать в чистую логику разблокировки.
    var snapshot: PermissionsSnapshot {
        PermissionsSnapshot(
            microphone: microphoneStatus,
            accessibility: accessibilityStatus,
            postEvent: postEventStatus
        )
    }

    /// Есть ли в Info.plist ключ `NSMicrophoneUsageDescription`. См. `PermissionsUnlockLogic`.
    var hasMicrophoneUsageDescription: Bool {
        PermissionsUnlockLogic.hasMicrophoneUsageDescription(infoDictionary: bundle.infoDictionary)
    }

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        refresh()
    }

    /// Переопрашивает все три статуса независимо друг от друга. Не показывает никаких
    /// системных промптов — только читает текущее состояние TCC.
    func refresh() {
        microphoneStatus = Self.map(AVCaptureDevice.authorizationStatus(for: .audio))
        accessibilityStatus = AXIsProcessTrusted() ? .authorized : .denied
        postEventStatus = CGPreflightPostEventAccess() ? .authorized : .denied
    }

    /// Запрашивает доступ к микрофону системным промптом. Не вызывается, если в Info.plist
    /// нет `NSMicrophoneUsageDescription` — вызов без него крешит процесс, а не возвращает отказ.
    func requestMicrophone() async {
        guard hasMicrophoneUsageDescription else { return }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
    }

    /// Показывает системный промпт доверия Accessibility. Отдельно от `refresh()` — промпт
    /// не должен всплывать при каждом опросе статуса, только по явному действию пользователя.
    func promptAccessibilityTrust() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
    }

    /// Запрашивает право отправлять синтетические события системным промптом.
    func requestPostEventAccess() {
        _ = CGRequestPostEventAccess()
        refresh()
    }

    /// Перепроверка по явной просьбе человека — «я выдал доступ, посмотри ещё раз».
    ///
    /// Отличается от `refresh()` тем, что спрашивает систему **запросами**, а не только
    /// опросом состояния. Это не перестраховка: поле 2026-09-02 — человек включил тумблер
    /// Универсального доступа, вернулся в онбординг, и строка осталась красной; помог только
    /// перезапуск приложения. `AXIsProcessTrusted()` и `CGPreflightPostEventAccess()` отвечают
    /// из кеша, взятого процессом, и выданное уже после старта разрешение они могут не увидеть
    /// до конца жизни процесса, — а `AXIsProcessTrustedWithOptions` и `CGRequestPostEventAccess`
    /// идут в TCC заново.
    ///
    /// Промпт при этом не всплывает лишний раз: у `AXIsProcessTrustedWithOptions` он выключен
    /// явно, а `CGRequestPostEventAccess()` на уже выданном праве возвращает `true` молча.
    /// Показать его он может только там, где права действительно нет, — то есть ровно тогда,
    /// когда человек и просил разобраться.
    func recheck() {
        let silent = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): false] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(silent)
        _ = CGRequestPostEventAccess()
        refresh()
    }

    /// Открывает нужную панель System Settings по URL-схеме `x-apple.systempreferences:`.
    func openSettings(_ panel: SettingsPanel) {
        guard let url = panel.url else { return }
        NSWorkspace.shared.open(url)
    }

    private static func map(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .denied
        }
    }
}
