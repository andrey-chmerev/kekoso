//
//  SenseVoiceChunkingLogic.swift
//  Kekoso
//

import Foundation

/// Правила нарезки длинного клипа для SenseVoiceSmall и склейки того, что вернулось с окон.
///
/// Заведено отдельно от `SenseVoiceASREngine` по общему правилу проекта: решение, где резать
/// и как склеивать, должно проверяться тестами без CoreML-моделей на диске — иначе оно не
/// проверяется вовсе (весов на машине сборки нет).
///
/// **Почему нарезка вообще нужна.** CoreML-препроцессор SenseVoice объявляет вход `waveform`
/// с диапазоном 3200…480000 сэмплов, то есть от 0.2 до 30 секунд при 16 кГц. Всё, что длиннее,
/// он отвергает целиком: «Size (1499858) of dimension (1) is not in allowed range
/// (3200..480000)». Соседние движки эту работу получают даром — FluidAudio сам режет длинный
/// вход для Parakeet, WhisperKit для Whisper, — а SenseVoice отдаёт клип одним куском, и
/// поэтому любая диктовка длиннее получаса секунд с этой моделью просто падала.
nonisolated enum SenseVoiceChunkingLogic {
    /// Потолок препроцессора — 30 с при 16 кГц.
    static let maximumWindowSamples = 480_000

    /// Нижняя граница препроцессора — 0.2 с при 16 кГц. Короче он тоже не принимает, поэтому
    /// слишком короткое окно дополняется тишиной (`padded(_:)`), а не отдаётся как есть.
    static let minimumWindowSamples = 3_200

    /// Перекрытие соседних окон — 2 с при 16 кГц.
    ///
    /// Без него слово, попавшее на стык, теряется или рвётся пополам: CTC-декодер видит
    /// оборванный звук и выдаёт обрывок. Две секунды — компромисс: заметно больше самого
    /// длинного слова обычной речи и всего 7% лишней работы на окно.
    static let overlapSamples = 32_000

    /// Сколько слов с конца уже собранного текста ищется в начале следующего окна
    /// (`merge(_:)`).
    ///
    /// Предел стоит не ради экономии, а против ложных швов, и потому взят с большим запасом:
    /// две секунды речи — это 5–6 слов у обычного темпа и вряд ли больше десятка у самого
    /// быстрого, тогда как **недобор** здесь опаснее перебора. Совпадение длиннее предела
    /// алгоритм не находит вовсе — и тогда перекрытие остаётся в тексте дважды, что человек
    /// увидит сразу. Тридцать слов подряд не повторяются в живой речи случайно.
    static let overlapWordLimit = 30

    /// Сколько слов по краю шва разрешено списать на обрывок.
    ///
    /// Окно начинается и заканчивается посреди звука, поэтому первое слово следующего куска и
    /// последнее слово предыдущего часто приходят огрызками («glish» вместо «english»).
    /// Два — с запасом на случай, когда модель разбивает такой огрызок ещё и надвое; больше
    /// брать нельзя, иначе склейка начнёт выбрасывать настоящую речь.
    static let brokenWordAllowance = 2

    /// Границы окон, на которые режется клип из `sampleCount` сэмплов.
    ///
    /// Клип, укладывающийся в потолок, отдаётся одним окном — нарезка ничего не меняет для
    /// обычной короткой диктовки. Длинный режется с шагом `maximum - overlap`, так что соседи
    /// перекрываются на `overlapSamples`.
    ///
    /// Последнее окно короче нижней границы препроцессора не бывает: если хвост оказался
    /// слишком коротким, окно **сдвигается назад** до `minimumWindowSamples` вместо
    /// дополнения тишиной. Настоящий звук в перекрытии лучше нулей: дубли всё равно снимет
    /// `merge(_:)`, а тишина на входе CTC даёт мусорные токены.
    static func windows(sampleCount: Int) -> [Range<Int>] {
        guard sampleCount > 0 else { return [] }
        guard sampleCount > maximumWindowSamples else { return [0..<sampleCount] }

        let step = maximumWindowSamples - overlapSamples
        var windows: [Range<Int>] = []
        var start = 0

        while start < sampleCount {
            let end = min(start + maximumWindowSamples, sampleCount)
            let adjustedStart = end - start < minimumWindowSamples
                ? max(0, end - minimumWindowSamples)
                : start
            windows.append(adjustedStart..<end)
            if end == sampleCount {
                break
            }
            start += step
        }

        return windows
    }

    /// Дополняет окно тишиной до нижней границы препроцессора.
    ///
    /// Нужно ровно для одного случая — весь клип короче 0.2 с (нажали и сразу отпустили).
    /// Окна длинного клипа до этого не доводит `windows(sampleCount:)`.
    static func padded(_ samples: [Float]) -> [Float] {
        guard samples.count < minimumWindowSamples, !samples.isEmpty else { return samples }
        return samples + [Float](repeating: 0, count: minimumWindowSamples - samples.count)
    }

    /// Склеивает тексты окон, снимая повтор на шве.
    ///
    /// Перекрытие в две секунды означает, что последние слова окна N и первые слова окна N+1 —
    /// это одна и та же речь, распознанная дважды. Ищется самое длинное совпадение: конец уже
    /// собранного текста против начала следующего куска.
    ///
    /// **Шов редко проходит ровно по границе слова.** Окно начинается посреди звука, и модель
    /// слышит обрывок: «…continuous english speech long enough» в одном окне и «glish long
    /// enough that…» в следующем. Дословное сравнение конца с началом такой шов не находит
    /// вовсе, и обрывок остаётся в тексте — это видно глазом. Поэтому совпадение ищется с
    /// поправкой на `brokenWordAllowance` мусорных слов по обе стороны шва: они выбрасываются
    /// вместе с повтором.
    ///
    /// Сравнение идёт по нормализованным словам (регистр и знаки препинания по краям
    /// отбрасываются), а в результат попадают слова **как их вернула модель**: SenseVoice
    /// отдаёт текст без пунктуации и в нижнем регистре, но постобработка приложения — нет, и
    /// склейка не должна зависеть от того, что именно пришло.
    static func merge(_ texts: [String]) -> String {
        var mergedWords: [String] = []

        for text in texts {
            let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard !words.isEmpty else { continue }
            guard !mergedWords.isEmpty else {
                mergedWords = words
                continue
            }

            let seam = seam(tail: mergedWords, head: words)
            mergedWords.removeLast(seam.droppedFromTail)
            mergedWords.append(contentsOf: words.dropFirst(seam.droppedFromHead))
        }

        return mergedWords.joined(separator: " ")
    }

    /// Что выбросить с каждой стороны шва: `droppedFromTail` слов с конца собранного текста
    /// и `droppedFromHead` слов с начала следующего куска (обрывок плюс сам повтор).
    private struct Seam {
        let droppedFromTail: Int
        let droppedFromHead: Int
    }

    /// Лучший шов: сначала самое длинное совпадение, при равной длине — то, что выбрасывает
    /// меньше слов.
    ///
    /// Совпадение ровно по границе слова принимается и в одно слово: потерять «and» из
    /// двухсекундного перекрытия дешевле, чем оставить его дважды. А вот совпадение с
    /// поправкой на обрывок требует минимум двух слов — иначе одно случайное совпадение
    /// съело бы соседние слова заодно с ним.
    private static func seam(tail: [String], head: [String]) -> Seam {
        let normalizedTail = tail.map(normalized)
        let normalizedHead = head.map(normalized)

        var best = Seam(droppedFromTail: 0, droppedFromHead: 0)
        var bestLength = 0

        for droppedFromTail in 0...min(brokenWordAllowance, tail.count) {
            let candidateTail = normalizedTail.dropLast(droppedFromTail)
            guard !candidateTail.isEmpty else { break }

            for leading in 0...min(brokenWordAllowance, head.count - 1) {
                let candidateHead = normalizedHead.dropFirst(leading)
                let limit = min(overlapWordLimit, candidateTail.count, candidateHead.count)
                let shortest = (droppedFromTail == 0 && leading == 0) ? 1 : 2
                guard limit >= shortest else { continue }

                for length in stride(from: limit, through: shortest, by: -1) where
                    Array(candidateTail.suffix(length)) == Array(candidateHead.prefix(length)) {
                    if length > bestLength {
                        bestLength = length
                        best = Seam(droppedFromTail: droppedFromTail, droppedFromHead: leading + length)
                    }
                    break
                }
            }
        }

        return best
    }

    /// Слово без регистра и без знаков препинания по краям — форма для сравнения, не для вывода.
    private static func normalized(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }
}
