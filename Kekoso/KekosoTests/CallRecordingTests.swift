//
//  CallRecordingTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты формата записи созвона. Формат живёт на диске дольше версии приложения, поэтому
/// проверяется не только round-trip, но и деградация: запись, сделанная будущей версией,
/// не должна делать нечитаемой всю папку записей.
@Suite("Формат записи созвона (CallRecording)")
struct CallRecordingTests {
    private let fixedID = UUID(uuidString: "6C3E1B62-6C0E-4B2A-9E1C-5A9D0C4E7F11") ?? UUID()
    private let fixedDate = Date(timeIntervalSince1970: 1_756_400_000)

    private func makeRecording(state: CallRecordingState = .ready) -> CallRecording {
        CallRecording(
            id: fixedID,
            startedAt: fixedDate,
            duration: 3612.5,
            state: state,
            lines: [
                CallTranscriptLine(track: .system, text: "Can you hear me?", startTime: 0.5, endTime: 2.0),
                CallTranscriptLine(track: .microphone, text: "Yes, loud and clear.", startTime: 2.2, endTime: 3.9)
            ],
            language: "en"
        )
    }

    @Test("Запись переживает кодирование и декодирование без потерь")
    func roundTripKeepsEverything() throws {
        let original = makeRecording()
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(CallRecording.self, from: data)
        #expect(restored == original)
    }

    @Test("Каждое состояние переживает round-trip, включая вложенные значения")
    func everyStateSurvivesRoundTrip() throws {
        let states: [CallRecordingState] = [
            .recording,
            .transcribing(0.42),
            .ready,
            .failed("disk is full")
        ]
        for state in states {
            let data = try JSONEncoder().encode(makeRecording(state: state))
            let restored = try JSONDecoder().decode(CallRecording.self, from: data)
            #expect(restored.state == state)
        }
    }

    @Test("Незнакомое состояние из будущей версии деградирует в failed, а не роняет запись")
    func unknownStateDegradesToFailed() throws {
        let json = """
        {
          "id": "\(fixedID.uuidString)",
          "startedAt": \(fixedDate.timeIntervalSinceReferenceDate),
          "duration": 12.0,
          "state": { "kind": "summarizing", "progress": 0.5 },
          "lines": [],
          "language": "en"
        }
        """
        let restored = try JSONDecoder().decode(CallRecording.self, from: Data(json.utf8))
        guard case .failed = restored.state else {
            Issue.record("Незнакомое состояние обязано деградировать в .failed, получено \(restored.state)")
            return
        }
        #expect(restored.id == fixedID)
    }

    @Test("Порядок реплик сохраняется — лента читается сверху вниз")
    func linesKeepTheirOrder() throws {
        let original = makeRecording()
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(CallRecording.self, from: data)
        #expect(restored.lines.map(\.text) == original.lines.map(\.text))
        #expect(restored.lines.first?.track == .system)
    }

    @Test("Дорожка знает, как называть говорящего — и это часть экспорта, а не только экрана")
    func trackNamesTheSpeaker() {
        #expect(RecordingTrack.microphone.speakerLabel == "You")
        #expect(RecordingTrack.system.speakerLabel == "Others")
        #expect(Set(RecordingTrack.allCases.map(\.speakerLabel)).count == RecordingTrack.allCases.count)
    }

    @Test("Идущая запись отличима от завершённой без разбора текста состояния")
    func inProgressIsAnswerableWithoutParsingText() {
        #expect(CallRecordingState.recording.isInProgress)
        #expect(CallRecordingState.transcribing(0.1).isInProgress)
        #expect(!CallRecordingState.ready.isInProgress)
        #expect(!CallRecordingState.failed("boom").isInProgress)
    }
}
