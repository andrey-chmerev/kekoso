//
//  CallTranscriptMergeLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты склейки двух стенограмм созвона в одну ленту.
///
/// Главное, что здесь проверяется, — **обе стороны отсева эха**: дубль из динамиков не должен
/// попасть в ленту дважды, но и законный повтор («да» с обеих сторон одновременно) не должен
/// пропасть. Цена ошибки несимметрична: лишний дубль человек прочтёт и поймёт, потерянную
/// реплику он не восстановит ничем.
@Suite("Склейка стенограмм созвона (CallTranscriptMergeLogic)")
struct CallTranscriptMergeLogicTests {
    private func segment(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> FileTranscriptSegment {
        FileTranscriptSegment(text: text, startTime: start, endTime: end)
    }

    /// Фраза в том виде, в каком её отдаёт модель: по токену на слово, с ведущим пробелом у
    /// каждого слова кроме первого.
    ///
    /// Настоящая форма входных данных важна: без ведущих пробелов склейка слов сливает соседние
    /// фразы в одну, и тест, подающий готовые предложения одним куском, проверяет не то, что
    /// происходит в жизни.
    private func phrase(_ text: String, from start: TimeInterval, to end: TimeInterval) -> [FileTranscriptSegment] {
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }

        let step = (end - start) / Double(words.count)
        return words.enumerated().map { index, word in
            FileTranscriptSegment(
                // Ведущий пробел у каждого слова, включая первое: так модель и отдаёт начало
                // новой фразы, и без него склейка приклеила бы её к предыдущей.
                text: index == 0 && start == 0 ? word : " " + word,
                startTime: start + Double(index) * step,
                endTime: start + Double(index + 1) * step
            )
        }
    }

    @Test("Реплики обеих сторон идут в хронологическом порядке с верной отметкой стороны")
    func bothSidesInChronologicalOrder() {
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("Hi, can you hear me?", from: 0.0, to: 1.8)
                + phrase("Great, let's start.", from: 5.0, to: 6.4),
            system: phrase("Yes, I hear you.", from: 2.0, to: 3.6)
        )

        #expect(lines.map(\.text) == ["Hi, can you hear me?", "Yes, I hear you.", "Great, let's start."])
        #expect(lines.map(\.track) == [.microphone, .system, .microphone])
    }

    @Test("Эхо динамиков в микрофоне выбрасывается, а системная реплика остаётся")
    func echoFromSpeakersIsDropped() {
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("So the deadline is Friday.", from: 10.1, to: 12.4),
            system: phrase("So the deadline is Friday.", from: 10.0, to: 12.3)
        )

        #expect(lines.count == 1)
        #expect(lines.first?.track == .system)
    }

    @Test("Эхо распознаётся несмотря на разный регистр и пунктуацию")
    func echoMatchIgnoresCaseAndPunctuation() {
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("so the DEADLINE is friday", from: 10.1, to: 12.4),
            system: phrase("So, the deadline is Friday!", from: 10.0, to: 12.3)
        )

        #expect(lines.count == 1)
        #expect(lines.first?.track == .system)
    }

    @Test("Одинаковые реплики без перекрытия по времени сохраняются обе — это не эхо")
    func sameTextFarApartIsNotEcho() {
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("Yes.", from: 30.0, to: 30.4),
            system: phrase("Yes.", from: 2.0, to: 2.4)
        )

        #expect(lines.count == 2)
        #expect(Set(lines.map(\.track)) == [.microphone, .system])
    }

    @Test("Едва задевающие друг друга реплики не считаются эхом — нужно существенное перекрытие")
    func barelyTouchingIntervalsAreNotEcho() {
        // Пересечение 0,1 с при длительности 2 с — это две стороны, заговорившие внахлёст,
        // а не одна реплика, услышанная дважды.
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("Okay", from: 12.2, to: 14.2),
            system: phrase("Okay", from: 10.3, to: 12.3)
        )

        #expect(lines.count == 2)
    }

    @Test("Эхо не вычёркивает системную реплику, даже если микрофонная пришла первой по времени")
    func echoDropsMicrophoneNotSystem() {
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("Let me share my screen", from: 4.0, to: 6.0),
            system: phrase("Let me share my screen", from: 4.2, to: 6.1)
        )

        #expect(lines.count == 1)
        #expect(lines.first?.track == .system)
        #expect(lines.first?.startTime == 4.2)
    }

    @Test("Одна системная реплика гасит только одно эхо, а не все совпадающие микрофонные")
    func oneSystemLineSilencesOnlyOneEcho() {
        // Человек действительно повторил за собеседником в другой момент — этот повтор законен.
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("ready", from: 5.0, to: 6.0) + phrase("ready", from: 20.0, to: 21.0),
            system: phrase("ready", from: 5.1, to: 6.1)
        )

        #expect(lines.count == 2)
        #expect(lines.contains { $0.track == .microphone && $0.startTime == 20.0 })
    }

    @Test("Пустой вход даёт пустую ленту, одна пустая дорожка не мешает второй")
    func emptyInputsAreHandled() {
        #expect(CallTranscriptMergeLogic.merge(microphone: [], system: []).isEmpty)

        let onlySystem = CallTranscriptMergeLogic.merge(microphone: [], system: phrase("Hello", from: 0, to: 1))
        #expect(onlySystem.map(\.track) == [.system])

        let onlyMicrophone = CallTranscriptMergeLogic.merge(microphone: phrase("Hello", from: 0, to: 1), system: [])
        #expect(onlyMicrophone.map(\.track) == [.microphone])
    }

    @Test("Подсловные токены собираются в слова и фразы, а не в ленту из слогов")
    func subwordTokensBecomeReadablePhrases() {
        // Ровно то, что модель отдала на живом созвоне 2026-08-29: слоги. Раньше каждый из них
        // становился отдельной репликой, и человек читал «Others: при / Others: ле / Others: та»
        // вместо «прилетает».
        let tokens = [
            segment("Дире", 0.0, 0.2), segment("ктор", 0.2, 0.4), segment(" Ц", 0.4, 0.5),
            segment("Р", 0.5, 0.6), segment("У", 0.6, 0.7), segment(" при", 0.7, 0.9),
            segment("ле", 0.9, 1.0), segment("та", 1.0, 1.1), segment("л", 1.1, 1.2),
            segment(" только", 1.2, 1.5)
        ]

        let lines = CallTranscriptMergeLogic.merge(microphone: [], system: tokens)

        #expect(lines.count == 1)
        #expect(lines.first?.text == "Директор ЦРУ прилетал только")
        #expect(lines.first?.startTime == 0.0)
        #expect(lines.first?.endTime == 1.5)
    }

    @Test("Эхо, распознанное с искажением, всё равно опознаётся как та же фраза")
    func distortedEchoIsStillEcho() {
        // Ровно случай с живого созвона: одна и та же фраза, услышанная напрямую и через
        // динамики, распозналась как «Чиновник…» и «Пиновник…». Строгое равенство её не ловит,
        // и человек получал две почти одинаковые реплики подряд.
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("Пиновник прилетает и мог бы встретиться", from: 1.1, to: 4.1),
            system: phrase("Чиновник прилетает и мог бы встретиться", from: 1.0, to: 4.0)
        )

        #expect(lines.count == 1)
        #expect(lines.first?.track == .system)
    }

    @Test("Короткие реплики сравниваются строго — «да» и «нет» не считаются одной фразой")
    func shortRepliesNeedExactMatch() {
        #expect(CallTranscriptMergeLogic.isSameUtterance("да", "да"))
        #expect(!CallTranscriptMergeLogic.isSameUtterance("да", "нет"))
        // Двух общих слов из трёх мало: это разные реплики.
        #expect(!CallTranscriptMergeLogic.isSameUtterance("да это так", "да это не так вовсе"))
    }

    @Test("Длинные реплики с одним искажённым словом считаются одной фразой")
    func longRepliesTolerateOneWrongWord() {
        #expect(CallTranscriptMergeLogic.isSameUtterance(
            "директор цру прилетал только для контактов",
            "директор цру прилетел только для контактов"
        ))
        // А вот половина разных слов — уже разные реплики.
        #expect(!CallTranscriptMergeLogic.isSameUtterance(
            "директор цру прилетал только для контактов",
            "директор цру улетел вчера без всяких контактов"
        ))
    }

    @Test("Односимвольные обрывки эха внутри чужой реплики в ленту не попадают")
    func singleCharacterEchoDebrisIsDropped() {
        // Так выглядела микрофонная дорожка на живом созвоне: собеседника было слышно из
        // динамиков, и модель выдала из этого огрызки по букве вперемешку с настоящей речью.
        let lines = CallTranscriptMergeLogic.merge(
            microphone: [segment("Ч", 1.0, 1.1), segment(" л", 2.0, 2.1)],
            system: phrase("Директор ЦРУ прилетал только для контактов", from: 0.5, to: 4.0)
        )

        #expect(lines.map(\.track) == [.system])
    }

    @Test("Короткая настоящая реплика внутри чужой сохраняется — это не обрывок")
    func shortRealReplyIsKept() {
        // «Да» посреди фразы собеседника — согласие, а не эхо. Порог в один символ выбран
        // именно для того, чтобы такие реплики не терялись.
        let lines = CallTranscriptMergeLogic.merge(
            microphone: phrase("Да", from: 1.0, to: 1.4),
            system: phrase("So we ship it on Friday then", from: 0.5, to: 4.0)
        )

        #expect(lines.count == 2)
        #expect(lines.contains { $0.track == .microphone && $0.text == "Да" })
    }

    @Test("Односимвольная реплика вне чужой речи остаётся — накрытие обязательно")
    func singleCharacterOutsideOthersSpeechIsKept() {
        let lines = CallTranscriptMergeLogic.merge(
            microphone: [segment("А", 10.0, 10.2)],
            system: phrase("Hello there", from: 0.5, to: 2.0)
        )

        #expect(lines.count == 2)
    }

    @Test("Пустые и пробельные сегменты в ленту не попадают")
    func blankSegmentsAreSkipped() {
        let lines = CallTranscriptMergeLogic.merge(
            microphone: [segment("   ", 0, 1)] + phrase("Real words", from: 2, to: 3),
            system: [segment("", 0.5, 1.5)]
        )

        #expect(lines.map(\.text) == ["Real words"])
    }
}
