//
//  RecordingsViewLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты того, что человек читает в разделе Recordings: заголовок, длительность, состояние,
/// порядок и когда действия доступны.
@Suite("Раздел записей созвонов (RecordingsViewLogic)")
struct RecordingsViewLogicTests {
    private func recording(
        startedAt: Date = Date(timeIntervalSince1970: 1_756_400_000),
        duration: TimeInterval = 120,
        state: CallRecordingState = .ready
    ) -> CallRecording {
        CallRecording(startedAt: startedAt, duration: duration, state: state)
    }

    @Test("Длительность часового созвона показывается с часами, короткого — без них")
    func durationFormatting() {
        #expect(RecordingsViewLogic.durationText(3753) == "1:02:33")
        #expect(RecordingsViewLogic.durationText(434) == "7:14")
        #expect(RecordingsViewLogic.durationText(9) == "0:09")
        #expect(RecordingsViewLogic.durationText(0) == "0:00")
    }

    @Test("Отрицательная длительность не даёт мусора на экране")
    func negativeDurationIsClamped() {
        // Часы машины могут прыгнуть назад посреди записи — на экране это не должно
        // превращаться в «-1:-05».
        #expect(RecordingsViewLogic.durationText(-42) == "0:00")
    }

    @Test("Состояние читается словами, а не кодом")
    func statusTexts() {
        #expect(RecordingsViewLogic.statusText(for: .recording) == "Recording…")
        #expect(RecordingsViewLogic.statusText(for: .transcribing(0.42)) == "Transcribing… 42%")
        #expect(RecordingsViewLogic.statusText(for: .ready) == "Ready")
        #expect(RecordingsViewLogic.statusText(for: .failed("The disk is full.")) == "The disk is full.")
    }

    @Test("Полоса прогресса есть только у идущего распознавания")
    func progressBarOnlyWhileTranscribing() {
        #expect(RecordingsViewLogic.progress(for: .transcribing(0.3)) == 0.3)
        #expect(RecordingsViewLogic.progress(for: .recording) == nil)
        #expect(RecordingsViewLogic.progress(for: .ready) == nil)
        #expect(RecordingsViewLogic.progress(for: .failed("boom")) == nil)
    }

    @Test("Прогресс за границами диапазона не ломает полосу")
    func progressIsClamped() {
        #expect(RecordingsViewLogic.progress(for: .transcribing(1.7)) == 1)
        #expect(RecordingsViewLogic.progress(for: .transcribing(-0.5)) == 0)
    }

    @Test("Действия недоступны, пока запись идёт или распознаётся")
    func actionsAreBlockedWhileBusy() {
        #expect(!RecordingsViewLogic.isActionable(recording(state: .recording)))
        #expect(!RecordingsViewLogic.isActionable(recording(state: .transcribing(0.9))))
        #expect(RecordingsViewLogic.isActionable(recording(state: .ready)))
        #expect(RecordingsViewLogic.isActionable(recording(state: .failed("boom"))))
    }

    @Test("Свежие записи показываются первыми")
    func newestFirst() {
        let older = recording(startedAt: Date(timeIntervalSince1970: 1_000_000))
        let newer = recording(startedAt: Date(timeIntervalSince1970: 2_000_000))

        let ordered = RecordingsViewLogic.displayOrder([older, newer])
        #expect(ordered.map(\.startedAt) == [newer.startedAt, older.startedAt])
    }

    @Test("Заголовок называет время созвона — по нему запись и опознают")
    func titleNamesTheMoment() {
        let title = RecordingsViewLogic.title(
            for: recording(startedAt: Date(timeIntervalSince1970: 1_756_400_000)),
            locale: Locale(identifier: "en_US")
        )
        #expect(!title.isEmpty)
        #expect(title.contains("2025") || title.contains("2026"))
    }

    @Test("Строка ленты называет сторону разговора")
    func lineTextNamesTheSpeaker() {
        let line = CallTranscriptLine(track: .system, text: "Friday works", startTime: 0, endTime: 1)
        #expect(RecordingsViewLogic.lineText(line) == "Others: Friday works")
    }

    @Test("Пустое состояние объясняет, что делать, а не сообщает о пустоте")
    func emptyStateExplainsTheNextStep() {
        #expect(RecordingsViewLogic.emptyStateMessage.contains("Start Call Recording"))
        #expect(RecordingsViewLogic.emptyStateMessage.contains("shortcut"))
        #expect(!RecordingsViewLogic.emptyStateMessage.isEmpty)
    }
}
