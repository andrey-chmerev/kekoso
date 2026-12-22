//
//  MenuBarIconLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("MenuBarIconLogic — состояния иконки в строке меню")
struct MenuBarIconLogicTests {
    /// AC10: в покое иконка шаблонная — её красит система под тему строки меню.
    @Test("покой красится системой: тон .template")
    func idleIsTemplate() {
        #expect(MenuBarIconLogic.tint(for: .idle) == .template)
    }

    /// AC11: запись — единственное состояние, где иконка красная.
    @Test("запись горит красным: тон .recording")
    func recordingIsRed() {
        #expect(MenuBarIconLogic.tint(for: .recording) == .recording)
    }

    /// AC12: распознавание отличается и от покоя, и от записи — красный означает ровно
    /// «микрофон слушает», и после отпускания клавиши гореть им уже нечестно.
    @Test("распознавание отличается от обоих остальных состояний")
    func processingIsItsOwnTint() {
        let processing = MenuBarIconLogic.tint(for: .processing)

        #expect(processing == .processing)
        #expect(processing != MenuBarIconLogic.tint(for: .idle))
        #expect(processing != MenuBarIconLogic.tint(for: .recording))
    }

    /// AC13, AC14: пункт остановки постоянен в меню, но нажимается только во время записи.
    /// В фазе распознавания останавливать уже нечего — запись кончилась вместе с хоткеем.
    @Test(
        "остановка активна только во время записи",
        arguments: [
            (RecordingState.idle, false),
            (RecordingState.recording, true),
            (RecordingState.processing, false)
        ]
    )
    func stopIsEnabledOnlyWhileRecording(state: RecordingState, expected: Bool) {
        #expect(MenuBarIconLogic.isStopEnabled(for: state) == expected)
    }

    /// Иконка кастомная, значит подпись обязана прийти от нас — иначе VoiceOver прочитает
    /// имя файла ассета. У каждого состояния она своя: подпись и есть то, чем состояние
    /// сообщается человеку, который цвета не различает.
    @Test("у каждого состояния своя accessibility-подпись")
    func everyStateHasItsOwnLabel() {
        let labels = [RecordingState.idle, .recording, .processing]
            .map(MenuBarIconLogic.accessibilityLabel(for:))

        #expect(Set(labels).count == 3)
        #expect(labels.allSatisfy { !$0.isEmpty })
    }

    @Test("иконка берётся из ассета MenuBarWave высотой 18 pt — размер строки меню")
    func assetIdentityIsFixed() {
        #expect(MenuBarIconLogic.assetName == "MenuBarWave")
        #expect(MenuBarIconLogic.height == 18)
    }
}

/// Тесты индикации второго конвейера — записи созвона — в строке меню.
///
/// Правило, которое здесь закрепляется: **диктовка важнее в отображении**. Она длится секунды и
/// требует реакции сейчас, запись созвона идёт час фоном; если во время созвона человек диктует,
/// иконка обязана показывать диктовку, иначе он не увидит, что его слышат в поле ввода.
@Suite("Иконка меню-бара во время записи созвона")
struct MenuBarIconCallRecordingTests {
    @Test("Запись созвона в покое красит иконку как запись")
    func callRecordingShowsRecordingTint() {
        #expect(MenuBarIconLogic.tint(for: .idle, isRecordingCall: true) == .recording)
        #expect(MenuBarIconLogic.tint(for: .idle, isRecordingCall: false) == .template)
    }

    @Test("Диктовка поверх записи созвона показывает диктовку, а не созвон")
    func dictationWinsOverCallRecording() {
        #expect(MenuBarIconLogic.tint(for: .recording, isRecordingCall: true) == .recording)
        #expect(MenuBarIconLogic.tint(for: .processing, isRecordingCall: true) == .processing)
    }

    @Test("VoiceOver отличает запись созвона от диктовки")
    func accessibilityLabelDistinguishesCallRecording() {
        #expect(MenuBarIconLogic.accessibilityLabel(for: .idle, isRecordingCall: true) == "Kekoso — recording a call")
        #expect(MenuBarIconLogic.accessibilityLabel(for: .idle, isRecordingCall: false) == "Kekoso")
        #expect(MenuBarIconLogic.accessibilityLabel(for: .recording, isRecordingCall: true) == "Kekoso — recording")
    }

    @Test("Пункт остановки записи созвона активен только во время записи")
    func stopCallItemIsEnabledOnlyWhileRecording() {
        #expect(MenuBarIconLogic.isStopCallEnabled(isRecordingCall: true))
        #expect(!MenuBarIconLogic.isStopCallEnabled(isRecordingCall: false))
    }
}
