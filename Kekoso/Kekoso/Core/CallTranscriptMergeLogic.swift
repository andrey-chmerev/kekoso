//
//  CallTranscriptMergeLogic.swift
//  Kekoso
//

import Foundation

/// Склейка двух стенограмм созвона — микрофонной и системной — в одну ленту реплик.
///
/// Чистая логика рядом с грязным координатором (`CallRecordingCoordinator`), по правилу проекта:
/// решение о том, что попадёт человеку в стенограмму, обязано проверяться тестами без живого
/// звука и без модели распознавания.
///
/// Задача не сводится к «слить и отсортировать». Без наушников микрофон слышит и собеседника из
/// динамиков, поэтому одна и та же фраза приходит дважды — с обеих дорожек (research.md
/// `call-recording`, Pitfall 11). Отсев такого эха и есть содержательная часть этого файла.
nonisolated enum CallTranscriptMergeLogic {
    /// Какую долю более короткой из двух реплик они обязаны делить, чтобы считаться одной и той
    /// же фразой, услышанной дважды.
    ///
    /// Половина — не круглое число ради красоты: две стороны регулярно говорят внахлёст, и
    /// пересечение в десятые доли секунды означает перебивание, а не эхо. Эхо же приходит на том
    /// же интервале с точностью до задержки динамик → микрофон, то есть перекрывается почти
    /// целиком.
    private static let echoOverlapShare = 0.5

    /// Пауза между словами, после которой начинается новая реплика.
    ///
    /// Шесть десятых секунды — это пауза между фразами в разговоре, а не между словами внутри
    /// фразы. Порог заметно больше обычного словесного зазора и заметно меньше паузы, которую
    /// человек делает, договорив.
    private static let phraseGap: TimeInterval = 0.6

    /// Пауза после точки, вопросительного или восклицательного знака, которой уже достаточно.
    ///
    /// Конец предложения — сильный признак сам по себе, и ждать от говорящего полноценной паузы
    /// после него не нужно: он уже сказал, что мысль закончена.
    private static let sentenceGap: TimeInterval = 0.2

    /// Длина, после которой реплика делится принудительно.
    ///
    /// Страховка от монолога без единой паузы: без неё вся речь диктора уехала бы в одну строку
    /// на пол-экрана.
    private static let maximumPhraseLength = 240

    /// От скольких слов реплика считается достаточно длинной, чтобы сравнивать её с допуском.
    private static let minimumWordsForFuzzyMatch = 3

    /// Какая доля слов должна совпасть, чтобы счесть две длинные реплики одной фразой.
    ///
    /// Четыре пятых: эхо искажает одно-два слова из фразы, а две стороны, случайно сказавшие
    /// разное, столько слов подряд не разделят.
    private static let sameUtteranceWordShare = 0.8

    /// Сливает расшифровки обеих дорожек в хронологическую ленту с отметкой стороны.
    ///
    /// - Parameters:
    ///   - microphone: **токены** расшифровки микрофонной дорожки — то, что говорил сам человек.
    ///   - system: токены расшифровки системной дорожки — то, что звучало из динамиков.
    /// - Returns: реплики в порядке произнесения; эхо динамиков в микрофоне вычеркнуто.
    ///
    /// На вход приходят именно токены модели — куски слов («ре», «зи», «ден», «том»), а не
    /// фразы: так их отдаёт `FileTranscribing`, и склейка по контракту лежит на следующих слоях.
    /// Пропустить её здесь означало ленту, где каждая реплика — один слог, а отсев эха не
    /// работает вовсе, потому что слоги совпадают у всех подряд (проверено полем 2026-08-29).
    static func merge(
        microphone: [FileTranscriptSegment],
        system: [FileTranscriptSegment]
    ) -> [CallTranscriptLine] {
        let systemLines = lines(from: system, track: .system)
        let microphoneLines = lines(from: microphone, track: .microphone)

        // Каждая системная реплика может погасить не больше одного эха: человек, повторивший за
        // собеседником в другой момент разговора, сказал это по-настоящему, и вычёркивать его
        // повтор нельзя. Отмеченные индексы — это и есть «система уже израсходована».
        var consumedSystemLines = Set<Int>()
        var keptMicrophoneLines: [CallTranscriptLine] = []

        for line in microphoneLines {
            if let echoSource = indexOfEchoSource(for: line, in: systemLines, excluding: consumedSystemLines) {
                consumedSystemLines.insert(echoSource)
                continue
            }
            if isEchoDebris(line, amid: systemLines) { continue }
            keptMicrophoneLines.append(line)
        }

        // Сортировка стабильная по построению: при совпадающем начале системная реплика идёт
        // первой — если фраза звучала и в динамиках, и в микрофоне, произнёс её собеседник.
        return (systemLines + keptMicrophoneLines).sorted { left, right in
            if left.startTime != right.startTime { return left.startTime < right.startTime }
            return left.track == .system && right.track == .microphone
        }
    }

    /// Ищет системную реплику, эхом которой является микрофонная.
    ///
    /// Признаков ровно два, и оба обязательны: существенное перекрытие по времени и совпадение
    /// нормализованного текста. Третьего — разницы громкости — здесь взять неоткуда: на вход
    /// приходит уже распознанный текст, а не звук.
    ///
    /// Тексты сравниваются с допуском, но осторожно. Полем 2026-08-29 видно, почему точного
    /// совпадения мало: одна и та же фраза, услышанная напрямую и через динамики, распозналась
    /// как «Чиновник прилетает…» и «Пиновник прилетает…» — эхо приходит слегка искажённым, и
    /// строгое равенство его не ловит. Поэтому длинные реплики (от трёх слов) считаются одной,
    /// если совпадает подавляющее большинство слов, а короткие — только при точном совпадении:
    /// у «да», «угу», «okay» слов слишком мало, чтобы доля что-то значила, и нечёткость там
    /// начала бы вычёркивать настоящие ответы человека.
    private static func indexOfEchoSource(
        for line: CallTranscriptLine,
        in systemLines: [CallTranscriptLine],
        excluding consumed: Set<Int>
    ) -> Int? {
        let normalized = normalize(line.text)
        guard !normalized.isEmpty else { return nil }

        for (index, candidate) in systemLines.enumerated() where !consumed.contains(index) {
            guard overlapsSubstantially(line, candidate) else { continue }
            guard isSameUtterance(normalized, normalize(candidate.text)) else { continue }
            return index
        }
        return nil
    }

    /// Одна ли это фраза, услышанная дважды.
    ///
    /// Короткие реплики — только точное совпадение. Длинные — с допуском на искажение эха.
    static func isSameUtterance(_ left: String, _ right: String) -> Bool {
        if left == right { return true }

        let leftWords = left.split(separator: " ").map(String.init)
        let rightWords = right.split(separator: " ").map(String.init)
        guard leftWords.count >= minimumWordsForFuzzyMatch,
              rightWords.count >= minimumWordsForFuzzyMatch else { return false }

        // Доля общих слов считается от более длинной реплики: эхо иногда прихватывает лишнее
        // слово, и делить на короткую значило бы засчитывать совпадение куску фразы.
        let common = Set(leftWords).intersection(Set(rightWords)).count
        let longest = max(leftWords.count, rightWords.count)
        return Double(common) / Double(longest) >= sameUtteranceWordShare
    }

    /// Обрывок эха, а не речь.
    ///
    /// Эхо из динамиков распознаётся моделью плохо и часто даёт не ту же фразу, что в системной
    /// дорожке, а огрызок в один символ. На живом созвоне 2026-08-29 микрофонная дорожка так и
    /// выглядела: «Ч», «л», «р», «ж», «.» — вперемешку с речью собеседника, которую микрофон
    /// слышал из динамиков. Совпадением текста такое не поймать, поэтому признак другой:
    /// **один символ, целиком накрытый чужой репликой по времени**.
    ///
    /// Порог намеренно жёсткий — ровно один символ. Двухбуквенные «да», «ок», «ну» — настоящие
    /// реплики, и терять их нельзя: цена потери выше цены лишней строки.
    private static func isEchoDebris(_ line: CallTranscriptLine, amid systemLines: [CallTranscriptLine]) -> Bool {
        let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 1 else { return false }

        return systemLines.contains { system in
            system.startTime <= line.startTime && system.endTime >= line.endTime
        }
    }

    /// Делят ли две реплики существенную часть общего времени.
    static func overlapsSubstantially(_ left: CallTranscriptLine, _ right: CallTranscriptLine) -> Bool {
        let overlap = min(left.endTime, right.endTime) - max(left.startTime, right.startTime)
        guard overlap > 0 else { return false }

        let shorter = min(left.endTime - left.startTime, right.endTime - right.startTime)
        // Реплика нулевой длительности — вырожденный случай распознавания; для неё достаточно
        // самого факта пересечения, делить на ноль здесь нечего.
        guard shorter > 0 else { return true }

        return overlap / shorter >= echoOverlapShare
    }

    /// Приводит текст к виду, в котором две записи одной фразы совпадают: без регистра, без
    /// пунктуации, с одиночными пробелами.
    static func normalize(_ text: String) -> String {
        let stripped = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(stripped).split(separator: " ").joined(separator: " ")
    }

    /// Собирает реплики ленты из токенов расшифровки.
    ///
    /// Склейка токенов в слова берётся готовой (`WordTimingLogic`) — правило «где кончается
    /// слово» на проект одно, и второй его копии быть не должно. А вот группировка слов в реплики
    /// здесь **своя**, не субтитровая.
    ///
    /// `SubtitleLogic.cues` решает другую задачу: уместить текст на экране поверх видео, поэтому
    /// режет по длине строки (42 знака) и скорости чтения (17 знаков в секунду). Для ленты
    /// разговора это неверная мера — быстрая речь разваливается на куски по два слова, и вместо
    /// реплики собеседника человек читает лесенку. Здесь реплика кончается там, где говорящий
    /// сделал паузу или закончил предложение.
    private static func lines(from tokens: [FileTranscriptSegment], track: RecordingTrack) -> [CallTranscriptLine] {
        SpeakerLogic.runs(tokens).flatMap { group in
            let tokens = group.map { Segment(text: $0.text, startTime: $0.startTime, endTime: $0.endTime) }
            return phrases(from: WordTimingLogic.words(from: tokens), track: track, speaker: group.first?.speaker)
        }
    }

    /// Группирует слова в реплики по паузам и концам предложений.
    static func phrases(
        from words: [WordTimingLogic.Word], track: RecordingTrack, speaker: Int? = nil
    ) -> [CallTranscriptLine] {
        var lines: [CallTranscriptLine] = []
        var current: [WordTimingLogic.Word] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current
                .map { $0.text.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            current = []

            guard !text.isEmpty else { return }
            lines.append(CallTranscriptLine(
                track: track,
                text: text,
                startTime: first.startTime,
                endTime: last.endTime, speaker: speaker
            ))
        }

        for word in words {
            if let previous = current.last, startsNewPhrase(after: previous, next: word, accumulated: current) {
                flush()
            }
            current.append(word)
        }
        flush()

        return lines
    }

    /// Кончилась ли реплика на предыдущем слове.
    private static func startsNewPhrase(
        after previous: WordTimingLogic.Word,
        next: WordTimingLogic.Word,
        accumulated: [WordTimingLogic.Word]
    ) -> Bool {
        let gap = next.startTime - previous.endTime
        if gap >= phraseGap { return true }

        let trimmed = previous.text.trimmingCharacters(in: .whitespaces)
        if let last = trimmed.last, ".!?…".contains(last), gap >= sentenceGap { return true }

        let length = accumulated.reduce(0) { $0 + $1.text.count }
        return length >= maximumPhraseLength
    }
}
