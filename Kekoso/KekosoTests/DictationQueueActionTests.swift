//
//  DictationQueueActionTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso

/// Тест чистого правила `DictationLogic.queueAction(for:)` (Task 27, R10, R32, AC10) —
/// отдельным файлом, а не внутри `DictationCoordinatorTests`: тот `struct` уже стоял вплотную
/// к лимиту `type_body_length` (300 строк), и один тест поверх него ломал swiftlint без
/// единой лишней строки настоящего кода. Реакция самой очереди на это правило —
/// `TranscriptionQueueDictationTests`, тем же приёмом разведена по той же причине.
@Suite("Правило диктовка ↔ очередь (DictationLogic.queueAction)")
struct DictationQueueActionTests {
    @Test(
        "хоткей во время диктовки всегда паузит очередь, вне диктовки — отпускает (Task 27, R32)",
        arguments: [
            (RecordingState.idle, DictationLogic.QueueDictationAction.resume),
            (RecordingState.recording, DictationLogic.QueueDictationAction.pauseActiveJob),
            (RecordingState.processing, DictationLogic.QueueDictationAction.pauseActiveJob)
        ]
    )
    func queueActionFollowsRecordingState(
        state: RecordingState,
        expected: DictationLogic.QueueDictationAction
    ) {
        #expect(DictationLogic.queueAction(for: state) == expected)
    }
}
