//
//  SubtitleLogic.swift
//  Kekoso
//

import Foundation

/// Сборка слов в реплики субтитров по правилам читаемости (R16).
///
/// Пороги — Netflix Timed Text Style Guide (общий и Russian): ≤42 символов в строке, ≤2 строки
/// в реплике, длительность реплики 0,833–7 с, скорость чтения ≤17 CPS (research.md ## Sources
/// «Субтитры»). Подсчёт символов — эвристика, не точная метрика: `String.count` считает
/// расширенные графемные кластеры (что ближе к «символам на экране», чем UTF-16 code units),
/// но не учитывает визуальную ширину (CJK, диакритику) — тот же приём, которым пользуются сами
/// отраслевые гайды (BBC Subtitle Guidelines, research.md, прямо предупреждают, что подсчёт
/// символов условен).
///
/// Дословность важнее косметики: распознавание даёт verbatim-текст, и мы его не редактируем и
/// не обрезаем. Когда лимит CPS физически недостижим без потери слов (речь быстрее 17 CPS, а
/// разбивать уже не на что — осталось одно слово) или когда само слово длиннее лимита строки
/// (перенос по буквам запрещён — разрывы только по границам слов), реплика не подгоняется под
/// лимит молча: факт превышения остаётся в `Cue.violations` (Pitfall 21 — там же обосновано для
/// CPS, а здесь распространено на длину строки по той же логике: разрывы только по словам).
///
/// `nonisolated`: чистая функция без побочных эффектов, как и `WordTimingLogic`, из которого
/// сюда приходят `Word`.
nonisolated enum SubtitleLogic {
    /// Слово с таймингами — тот же тип, что отдаёт `WordTimingLogic`, отдельного варианта тут не заводим.
    typealias Word = WordTimingLogic.Word

    /// Какое ограничение читаемости реплика не удержала, несмотря на разбиение по границам слов.
    /// Отдельные случаи, а не один общий флаг: у длинной строки и быстрой речи разная причина
    /// и разное решение вызывающей стороны, схлопывать их в `Bool` — терять информацию.
    enum ReadabilityViolation: Sendable, Equatable, Hashable {
        /// В реплике есть строка длиннее `maxLineLength` — потому что это одно слово длиннее лимита.
        case lineTooLong
        /// Скорость чтения реплики выше `maxCPS`, и реплика уже не длиннее одного слова —
        /// разбивать дальше некуда без потери текста.
        case readingTooFast
    }

    /// Одна реплика субтитров: строки текста и границы показа на экране.
    struct Cue: Sendable, Equatable {
        let lines: [String]
        let start: TimeInterval
        let end: TimeInterval
        /// Пусто, если реплика уложилась во все правила читаемости; иначе — какие именно нарушены.
        let violations: Set<ReadabilityViolation>
    }

    /// Группирует слова в реплики субтитров.
    ///
    /// - Parameters:
    ///   - words: слова в порядке появления (например, `WordTimingLogic.words(from:)`).
    ///   - maxLineLength: максимум символов в строке (Netflix Russian: 42).
    ///   - maxLines: максимум строк в реплике (Netflix: 2).
    ///   - minDuration: минимальная длительность показа реплики (Netflix: 0,833 с) — реплика
    ///     короче удерживается на экране дольше произнесённого текста.
    ///   - maxDuration: максимальная длительность реплики (Netflix: 7 с).
    ///   - maxCPS: максимальная скорость чтения, символов в секунду (Netflix Russian: 17).
    /// - Returns: реплики в порядке слов; разрывы — только по границам слов, ни одно слово
    ///   не теряется и не изменяется.
    static func cues(
        from words: [Word],
        maxLineLength: Int = 42,
        maxLines: Int = 2,
        minDuration: TimeInterval = 0.833,
        maxDuration: TimeInterval = 7,
        maxCPS: Double = 17
    ) -> [Cue] {
        guard !words.isEmpty else { return [] }

        let groups = groupByLinesAndDuration(
            words, maxLineLength: maxLineLength, maxLines: maxLines, maxDuration: maxDuration
        )
        let splitGroups = groups.flatMap { splitForReadingSpeed($0, maxCPS: maxCPS, minDuration: minDuration) }

        return splitGroups.map { group in
            makeCue(from: group, maxLineLength: maxLineLength, minDuration: minDuration, maxCPS: maxCPS)
        }
    }

    // MARK: - Разбиение по длине строки и длительности

    /// Жадно набирает слова в группы, пока текст помещается в `maxLines` строк по
    /// `maxLineLength` символов и длительность не превышает `maxDuration`. Одиночное слово
    /// принимается в группу всегда — даже если оно само длиннее лимита строки или дольше
    /// `maxDuration`: разбивать его больше не на что, дословность важнее лимита.
    private static func groupByLinesAndDuration(
        _ words: [Word],
        maxLineLength: Int,
        maxLines: Int,
        maxDuration: TimeInterval
    ) -> [[Word]] {
        var groups: [[Word]] = []
        var current: [Word] = []

        for word in words {
            let candidate = current + [word]
            let fitsAsSingleWord = candidate.count == 1
            let lineCount = wrapLines(for: candidate, maxLineLength: maxLineLength).count
            let candidateDuration = duration(of: candidate)

            if fitsAsSingleWord || (lineCount <= maxLines && candidateDuration <= maxDuration) {
                current = candidate
            } else {
                groups.append(current)
                current = [word]
            }
        }

        if !current.isEmpty {
            groups.append(current)
        }

        return groups
    }

    // MARK: - Разбиение по скорости чтения

    /// Делит группу пополам по границе слова, пока скорость чтения не уложится в `maxCPS`.
    /// Останавливается на одиночном слове — дальше без потери текста не разбить, дальнейшая
    /// проверка CPS на этот случай выполняется уже в `makeCue` и выражается в `violations`.
    private static func splitForReadingSpeed(_ words: [Word], maxCPS: Double, minDuration: TimeInterval) -> [[Word]] {
        guard words.count > 1 else { return [words] }
        guard readingSpeed(of: words, minDuration: minDuration) > maxCPS else { return [words] }

        let mid = words.count / 2
        let left = Array(words[..<mid])
        let right = Array(words[mid...])

        return splitForReadingSpeed(left, maxCPS: maxCPS, minDuration: minDuration)
            + splitForReadingSpeed(right, maxCPS: maxCPS, minDuration: minDuration)
    }

    // MARK: - Сборка готовой реплики

    private static func makeCue(
        from words: [Word], maxLineLength: Int, minDuration: TimeInterval, maxCPS: Double
    ) -> Cue {
        let start = words[0].startTime
        let end = max(words[words.count - 1].endTime, start + minDuration)
        let lines = wrapLines(for: words, maxLineLength: maxLineLength)

        var violations: Set<ReadabilityViolation> = []
        if lines.contains(where: { $0.count > maxLineLength }) {
            violations.insert(.lineTooLong)
        }
        if readingSpeed(of: words, minDuration: minDuration) > maxCPS {
            violations.insert(.readingTooFast)
        }

        return Cue(lines: lines, start: start, end: end, violations: violations)
    }

    // MARK: - Общие вычисления

    /// Заворачивает слова в строки, заполняя текущую строку, пока хватает `maxLineLength`
    /// символов, и открывая новую по границе слова. Слово длиннее лимита получает строку
    /// целиком — по буквам не переносим (см. doc-комментарий типа про дословность).
    private static func wrapLines(for words: [Word], maxLineLength: Int) -> [String] {
        var lines: [String] = []
        var currentLine = ""

        for word in words {
            if currentLine.isEmpty {
                currentLine = word.text
            } else if currentLine.count + 1 + word.text.count <= maxLineLength {
                currentLine += " " + word.text
            } else {
                lines.append(currentLine)
                currentLine = word.text
            }
        }

        if !currentLine.isEmpty {
            lines.append(currentLine)
        }

        return lines
    }

    private static func duration(of words: [Word]) -> TimeInterval {
        guard let first = words.first, let last = words.last else { return 0 }
        return last.endTime - first.startTime
    }

    /// CPS считается по фактической длительности показа (с учётом пола `minDuration`) — реплика,
    /// растянутая до минимума на экране, читается спокойнее, чем предполагает сырой тайминг слов.
    private static func readingSpeed(of words: [Word], minDuration: TimeInterval) -> Double {
        let charCount = words.reduce(0) { $0 + $1.text.count } + max(0, words.count - 1)
        let displayDuration = max(duration(of: words), minDuration)
        guard displayDuration > 0 else { return .infinity }
        return Double(charCount) / displayDuration
    }
}
