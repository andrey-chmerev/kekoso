//
//  RecordingNoticeLogicTests.swift
//  KekosoTests
//

import Testing
import UserNotifications
@testable import Kekoso

/// AC9: в режимах без панели сообщение уходит системным уведомлением — но только если
/// разрешение уже выдано. Спрашивать его посреди диктовки нельзя, а значит и слать при
/// невыданном разрешении нечего.
@Suite("Доставка сообщений диктовки (RecordingNoticeLogic)")
struct RecordingNoticeLogicTests {
    @Test("выданное разрешение пропускает уведомление")
    func authorizedDelivers() {
        #expect(RecordingNoticeLogic.shouldDeliver(status: .authorized))
    }

    /// Временное разрешение выдаётся без вопроса человеку и означает «показывать тихо» —
    /// ровно то, чем и является сообщение о подмене микрофона.
    @Test("временное разрешение тоже пропускает уведомление")
    func provisionalDelivers() {
        #expect(RecordingNoticeLogic.shouldDeliver(status: .provisional))
    }

    /// Ключевая ветка AC9: разрешения не спрашивали — значит и говорить не о чем. Молчание,
    /// а не системный промпт поверх чужого окна, в котором человек прямо сейчас диктует.
    @Test(
        "без разрешения приложение молчит",
        arguments: [UNAuthorizationStatus.notDetermined, .denied]
    )
    func unauthorizedStaysSilent(status: UNAuthorizationStatus) {
        #expect(!RecordingNoticeLogic.shouldDeliver(status: status))
    }

    // MARK: - REV-57: разрешение спрашивают там, где человек включает перевод

    /// Отказы перевода и «перевод не настроен» идут только уведомлением; если система ещё не
    /// спрашивала разрешения, спросить обязан успешный «Verify» ключа — иначе человек без
    /// длинных файлов в очереди никогда не увидел бы ни одного сообщения перевода.
    @Test("разрешение спрашивают только пока система его ещё не спрашивала")
    func permissionIsRequestedOnlyWhenNotDetermined() {
        #expect(RecordingNoticeLogic.shouldRequestPermission(status: .notDetermined))
    }

    // `.ephemeral` на macOS недоступен (App Clips) — покрывается веткой `default` в реализации.
    @Test(
        "любой уже данный ответ системы — не повод спрашивать снова",
        arguments: [UNAuthorizationStatus.denied, .authorized, .provisional]
    )
    func permissionIsNotRequestedOnceAnswered(status: UNAuthorizationStatus) {
        #expect(!RecordingNoticeLogic.shouldRequestPermission(status: status))
    }
}
