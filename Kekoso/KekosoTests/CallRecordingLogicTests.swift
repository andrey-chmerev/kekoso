//
//  CallRecordingLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты решений записи созвона: что сохранять, как показывать прогресс и что делать, когда из
/// двух дорожек распозналась одна.
///
/// Последнее — главное правило фичи: **одна уцелевшая дорожка это результат**. Если оно
/// когда-нибудь сломается, человек, у которого отвалился микрофон, потеряет и весь разговор
/// с собеседниками, который записался прекрасно.
@Suite("Решения записи созвона (CallRecordingLogic)")
struct CallRecordingLogicTests {
    private func segment(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> FileTranscriptSegment {
        FileTranscriptSegment(text: text, startTime: start, endTime: end)
    }

    @Test("Случайное нажатие не создаёт запись")
    func accidentalTapIsNotKept() {
        #expect(!CallRecordingLogic.isWorthKeeping(duration: 0))
        #expect(!CallRecordingLogic.isWorthKeeping(duration: 2.9))
        #expect(CallRecordingLogic.isWorthKeeping(duration: 3))
        #expect(CallRecordingLogic.isWorthKeeping(duration: 3600))
    }

    @Test("Прогресс усредняется по дорожкам, а не берётся минимумом")
    func progressIsAveraged() {
        // Движок один и распознаёт по очереди: пока вторая дорожка ждёт, минимум держал бы
        // полосу на нуле половину времени работы.
        #expect(CallRecordingLogic.progress(system: 1.0, microphone: 0.0) == 0.5)
        #expect(CallRecordingLogic.progress(system: 0.4, microphone: 0.6) == 0.5)
    }

    @Test("Прогресс единственной дорожки — это её собственный прогресс")
    func progressWithOneTrack() {
        #expect(CallRecordingLogic.progress(system: 0.75, microphone: nil) == 0.75)
        #expect(CallRecordingLogic.progress(system: nil, microphone: 0.25) == 0.25)
        #expect(CallRecordingLogic.progress(system: nil, microphone: nil) == 0)
    }

    @Test("Обе дорожки распознаны — лента собрана из обеих")
    func bothTracksMakeOneFeed() {
        let outcome = CallRecordingLogic.outcome(
            system: [segment("Hello", 0, 1)],
            microphone: [segment("Hi there", 2, 3)],
            language: "en"
        )

        guard case .ready(let lines, let language) = outcome else {
            Issue.record("Ожидалась готовая лента, получено \(outcome)")
            return
        }
        #expect(lines.map(\.track) == [.system, .microphone])
        #expect(language == "en")
    }

    @Test("Провал микрофона оставляет разговор с собеседниками, а не теряет запись")
    func microphoneFailureKeepsTheOtherSide() {
        let outcome = CallRecordingLogic.outcome(
            system: [segment("The deadline is Friday", 0, 2)],
            microphone: nil,
            language: nil
        )

        guard case .ready(let lines, _) = outcome else {
            Issue.record("Ожидалась готовая лента из одной дорожки, получено \(outcome)")
            return
        }
        #expect(lines.map(\.track) == [.system])
    }

    @Test("Провал системной дорожки оставляет собственные реплики")
    func systemFailureKeepsYourSide() {
        let outcome = CallRecordingLogic.outcome(
            system: nil,
            microphone: [segment("Let me check", 0, 2)],
            language: nil
        )

        guard case .ready(let lines, _) = outcome else {
            Issue.record("Ожидалась готовая лента из одной дорожки, получено \(outcome)")
            return
        }
        #expect(lines.map(\.track) == [.microphone])
    }

    @Test("Провал обеих дорожек — единственный случай, когда запись объявляется неудачной")
    func bothFailuresMakeItFailed() {
        let outcome = CallRecordingLogic.outcome(system: nil, microphone: nil, language: nil)

        guard case .failed(let reason) = outcome else {
            Issue.record("Ожидался провал, получено \(outcome)")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test("Пустая расшифровка обеих дорожек — это готовая пустая лента, а не ошибка")
    func silentCallIsReadyNotFailed() {
        // Весь созвон промолчали — законный исход, и показывать его как поломку нельзя.
        let outcome = CallRecordingLogic.outcome(system: [], microphone: [], language: nil)

        guard case .ready(let lines, _) = outcome else {
            Issue.record("Ожидалась готовая лента, получено \(outcome)")
            return
        }
        #expect(lines.isEmpty)
    }

    @Test("В очередь идут только дорожки, у которых есть файл")
    func onlyExistingTracksAreQueued() {
        let systemURL = URL(fileURLWithPath: "/tmp/rec/system.m4a")
        let tracks = CallRecordingLogic.tracksToTranscribe(from: [.system: systemURL])

        #expect(tracks.count == 1)
        #expect(tracks.first?.0 == .system)
        #expect(tracks.first?.1 == systemURL)
    }

    @Test("Порядок дорожек в очереди устойчив — микрофон первым, как в перечислении")
    func trackOrderIsStable() {
        let urls: [RecordingTrack: URL] = [
            .system: URL(fileURLWithPath: "/tmp/rec/system.m4a"),
            .microphone: URL(fileURLWithPath: "/tmp/rec/microphone.m4a")
        ]
        // Порядок обхода словаря не детерминирован, а очередь распознаёт строго по порядку
        // постановки — без стабильного порядка две записи подряд распознавались бы в разной
        // последовательности.
        #expect(CallRecordingLogic.tracksToTranscribe(from: urls).map(\.0) == RecordingTrack.allCases)
    }
}
