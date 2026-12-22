//
//  WordTimingLogic.swift
//  Kekoso
//

import Foundation

/// Склейка подсловных токенов в слова с сохранением таймкодов (R14 → R16 через Task 6).
///
/// `ASREngine` отдаёт расшифровку файла как `[Segment]` подсловных токенов (BPE/SentencePiece,
/// см. `ASR/ASREngine.swift:18-36` и R14) — субтитрам же нужны слова целиком, чтобы считать
/// длину строки и скорость чтения (R16). Правило склейки: токен, начинающийся с пробельного
/// символа, открывает новое слово; остальные токены дописываются к текущему.
///
/// Портировано с атрибуцией из `WordTimingMerger.mergeTokensIntoWords` (FluidAudio CLI,
/// `Sources/FluidAudioCLI/Commands/ASR/Parakeet/SlidingWindow/TranscribeCommand.swift`,
/// Apache License 2.0) и упрощено под наш тип `Segment` — без поля `confidence`, которого
/// у нас нет.
///
/// `nonisolated`: чистая функция без побочных эффектов, вызывается из фонового конвейера
/// распознавания файлов (не `MainActor`) — синхронный вызов из фоновой изоляции при дефолтной
/// `MainActor`-изоляции проекта потребовал бы `await` без явного `nonisolated`.
nonisolated enum WordTimingLogic {
    /// Одно слово с границами времени первого и последнего склеенного в него токена.
    struct Word: Sendable, Equatable {
        let text: String
        let startTime: TimeInterval
        let endTime: TimeInterval
    }

    /// То же слово плюс диапазон токенов, из которых оно склеено.
    ///
    /// Нужен тем, кто не показывает слово, а **правит** его на месте: словарь пользователя
    /// сравнивает целые слова, а токены — куски («ре», «се», «п», «ш», «н»), и правило
    /// не совпадёт ни с одним из них по отдельности. Зная диапазон, исправленное слово можно
    /// вернуть в поток токенов, не потеряв тайминги (`TranscriptionQueue.corrected(_:)`).
    struct WordSpan: Sendable, Equatable {
        let text: String
        let startTime: TimeInterval
        let endTime: TimeInterval
        /// Индексы токенов исходного массива, попавшие в это слово.
        let tokenRange: Range<Int>
    }

    /// Собирает слова из подсловных токенов.
    ///
    /// - Parameter tokens: токены расшифровки в порядке появления, `Segment.text` — кусок
    ///   слова (возможно, с ведущим пробелом), `startTime`/`endTime` — тайминги токена.
    /// - Returns: слова в том же порядке; токен из одних пробелов не порождает пустое слово.
    static func words(from tokens: [Segment]) -> [Word] {
        wordSpans(in: tokens).map { Word(text: $0.text, startTime: $0.startTime, endTime: $0.endTime) }
    }

    /// Та же склейка, что и `words(from:)`, но с диапазонами токенов.
    ///
    /// Единственная реализация правила на проект — `words(from:)` построена поверх неё.
    /// Второй копии правила быть не должно: разойдясь, они разошлись бы именно в границах
    /// слова, то есть в том, что человек увидит и в субтитрах, и в заменах словаря.
    static func wordSpans(in tokens: [Segment]) -> [WordSpan] {
        var spans: [WordSpan] = []
        var currentText = ""
        var currentStartTime: TimeInterval?
        var currentEndTime: TimeInterval = 0
        var currentFirstIndex = 0

        func closeCurrent(endingBefore index: Int) {
            guard !currentText.isEmpty, let startTime = currentStartTime else { return }
            spans.append(WordSpan(
                text: currentText,
                startTime: startTime,
                endTime: currentEndTime,
                tokenRange: currentFirstIndex..<index
            ))
        }

        for (index, token) in tokens.enumerated() {
            let text = token.text

            if text.hasPrefix(" ") || text.hasPrefix("\n") || text.hasPrefix("\t") {
                closeCurrent(endingBefore: index)
                currentText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                currentStartTime = currentText.isEmpty ? nil : token.startTime
                currentEndTime = token.endTime
                currentFirstIndex = index
            } else {
                if currentStartTime == nil {
                    currentStartTime = token.startTime
                    currentFirstIndex = index
                }
                currentText += text
                currentEndTime = token.endTime
            }
        }

        closeCurrent(endingBefore: tokens.count)
        return spans
    }
}
