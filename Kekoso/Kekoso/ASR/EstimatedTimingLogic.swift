//
//  EstimatedTimingLogic.swift
//  Kekoso
//

import Foundation

/// Оценочные таймкоды для движков, которые их не отдают.
///
/// Нужны ровно одному семейству — SenseVoice: его CoreML-модель возвращает текст окна и ничего
/// не говорит о том, когда внутри окна прозвучало каждое слово. Parakeet отдаёт времена токенов,
/// Whisper — времена слов; SenseVoice не отдаёт ничего.
///
/// А таймкоды в проекте несущие: на них стоят субтитры (`SubtitleLogic`), словарные замены
/// (`WordTimingLogic`) и лента реплик созвона (`CallTranscriptMergeLogic`) — последняя без них
/// не может ни разделить реплики по паузам, ни отсеять эхо динамиков. Сегменты с нулевым
/// временем сломали бы всё это молча, поэтому лучше честная оценка, чем нули.
///
/// **Чего эта оценка не умеет.** Она раскладывает слова окна равномерно и потому не видит пауз:
/// молчание внутри окна распределяется по словам вместе с речью. Для субтитров это заметно, для
/// ленты созвона — тоже (реплики выходят крупнее, чем были на самом деле). Точные времена даёт
/// выбор Parakeet или Whisper в библиотеке моделей — это ограничение самой модели, а не нашего
/// кода.
nonisolated enum EstimatedTimingLogic {
    /// Раскладывает текст окна по времени равномерно.
    ///
    /// - Parameters:
    ///   - text: распознанный текст окна.
    ///   - start: время начала окна в записи.
    ///   - end: время конца окна.
    ///   - skippingLeadingShare: какую долю слов отбросить с начала — перекрытие с предыдущим
    ///     окном, уже попавшее в ленту. Ноль для первого окна.
    /// - Returns: по сегменту на слово, с ведущим пробелом у всех кроме самого первого, — в том
    ///   же виде, в каком токены приходят от остальных движков (иначе склейка слов на следующем
    ///   слое слепит соседние фразы).
    static func segments(
        text: String,
        from start: TimeInterval,
        to end: TimeInterval,
        skippingLeadingShare: Double = 0
    ) -> [Segment] {
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty, end > start else { return [] }

        let skipped = min(words.count, Int((Double(words.count) * skippingLeadingShare).rounded()))
        let remaining = words.count - skipped
        guard remaining > 0 else { return [] }

        // Шаг считается по **всем** словам окна, а не по оставшимся: отброшенные слова заняли
        // своё время в начале окна, и растягивать остаток на весь интервал значило бы сдвинуть
        // всю запись назад.
        let step = (end - start) / Double(words.count)

        return words.enumerated().dropFirst(skipped).map { index, word in
            Segment(
                text: index == 0 ? word : " " + word,
                startTime: start + Double(index) * step,
                endTime: start + Double(index + 1) * step
            )
        }
    }
}
