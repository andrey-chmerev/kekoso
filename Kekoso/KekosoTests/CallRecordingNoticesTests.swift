//
//  CallRecordingNoticesTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты того, что запись созвона говорит человеку в двух случаях, которых приложение не может
/// установить само: не выдано разрешение и не предупреждены собеседники.
@Suite("Уведомления записи созвона (CallRecordingNotices)")
struct CallRecordingNoticesTests {
    @Test("Напоминание о согласии показывается ровно один раз за всё время")
    func consentReminderIsShownOnce() {
        #expect(CallRecordingNotices.shouldShowConsentReminder(hasShownBefore: false))
        #expect(!CallRecordingNotices.shouldShowConsentReminder(hasShownBefore: true))
    }

    @Test("Напоминание говорит, что предупредить собеседников — дело человека")
    func consentReminderPutsTheChoiceOnTheUser() {
        let text = CallRecordingNotices.consentReminder

        #expect(text.contains("up to you"))
        // И не притворяется юридической консультацией: правила различаются от страны к стране,
        // и утверждать за человека, что законно там, где он находится, приложение не вправе.
        #expect(!text.contains("legal in your"))
        #expect(!text.contains("you may record"))
    }

    @Test("Подсказка о разрешении осторожна в формулировке — уверенности у нас нет")
    func silenceNoticeDoesNotClaimCertainty() {
        let text = CallRecordingNotices.systemAudioSilent

        // Спросить систему о статусе разрешения нечем, и объявлять отказ, когда человек просто
        // сидит в тихом созвоне, значит врать с той же вероятностью, с какой помогать.
        #expect(text.contains("isn’t hearing"))
        #expect(!text.lowercased().contains("denied"))
        #expect(text.contains("System Settings"))
    }

    @Test("Ссылка в Системные настройки ведёт в раздел приватности")
    func privacyLinkPointsAtPrivacy() throws {
        let url = try #require(CallRecordingNotices.privacySettingsURL)

        #expect(url.scheme == "x-apple.systempreferences")
        #expect(url.absoluteString.contains("Privacy"))
    }

    @Test("Настройка запоминает показ напоминания и переживает перезапуск")
    func preferenceRemembersTheReminder() {
        let defaults = UserDefaults(suiteName: "call-recording-notices-\(UUID().uuidString)")
        guard let defaults else {
            Issue.record("Не удалось создать изолированные UserDefaults")
            return
        }
        defer { defaults.removeSuite(named: defaults.description) }

        var preferences = AppPreferences(defaults: defaults)
        #expect(!preferences.callRecordingConsentShown)

        preferences.callRecordingConsentShown = true
        #expect(AppPreferences(defaults: defaults).callRecordingConsentShown)
    }
}
