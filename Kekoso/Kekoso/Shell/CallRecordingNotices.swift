//
//  CallRecordingNotices.swift
//  Kekoso
//

import AppKit
import Foundation

/// Тексты, которые запись созвона говорит человеку, и решения о том, когда их говорить.
///
/// Два повода, и оба про то, чего приложение не может узнать само. Первый — разрешение на запись
/// системного звука: спросить систему о его статусе нечем, и единственный признак отказа —
/// тишина в дорожке (research.md `call-recording`, Pitfall 3). Второй — согласие собеседников:
/// это не техническое условие, а обязанность человека, и приложение может только напомнить о ней
/// вовремя.
nonisolated enum CallRecordingNotices {
    /// Подсказка, когда системная дорожка молчит подозрительно долго.
    ///
    /// Формулировка осторожная: «isn’t hearing», а не «permission denied». Спросить систему мы не
    /// можем, и уверенно объявлять отказ, когда человек просто сидит в тихом созвоне, — значит
    /// врать ему с той же вероятностью, с какой помогать.
    static var systemAudioSilent: String {
        Localized.text("""
            Kekoso isn’t hearing system audio. If the call sounds fine to you, allow audio recording \
            for Kekoso in System Settings › Privacy & Security.
            """)
    }

    /// Однократное напоминание перед самой первой записью.
    ///
    /// Не юридическая формула и не запрос согласия: правила записи разговоров различаются от
    /// страны к стране, и приложение не может решить за человека, что законно там, где он
    /// находится. Оно может ровно одно — напомнить, что это его решение, до того как запись
    /// началась, а не после.
    /// Запись пошла заметно позже нажатия — Core Audio поднимал устройство.
    ///
    /// Сообщается фактом и числом, без обещаний починить: задержку задаёт железо, и на
    /// Bluetooth-гарнитуре она может быть в секундах. Человеку важно знать не «почему», а
    /// «с какого момента его слышно».
    static func startDelayed(bySeconds seconds: TimeInterval) -> String {
        Localized.text("""
            Recording started \(Int(seconds.rounded())) s after the shortcut — the audio device \
            took that long to open. Anything said before that is not in the recording.
            """)
    }

    static var consentReminder: String {
        Localized.text("""
            Kekoso will record this call on your Mac. Telling the other participants that they are \
            being recorded is up to you — in many places it is required by law.
            """)
    }

    /// Нужно ли показать напоминание о согласии перед этой записью.
    static func shouldShowConsentReminder(hasShownBefore: Bool) -> Bool {
        !hasShownBefore
    }

    /// Панель настроек, куда ведёт кнопка из подсказки о разрешении.
    ///
    /// Точное имя раздела в Системных настройках различается между 14.4, 15 и 26, и полагаться
    /// на него в тексте нельзя (см. `field-checks.md`). Ссылка же работает во всех трёх: она
    /// открывает раздел приватности, а дальше человек видит нужный пункт своими глазами.
    static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")

    /// Открывает Системные настройки на разделе приватности.
    @MainActor
    static func openPrivacySettings() {
        guard let privacySettingsURL else { return }
        NSWorkspace.shared.open(privacySettingsURL)
    }
}
