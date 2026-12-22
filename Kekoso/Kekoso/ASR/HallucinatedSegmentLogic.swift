//
//  HallucinatedSegmentLogic.swift
//  Kekoso
//

import Foundation

/// Громкость записи по окнам — карта того, где в файле вообще есть звук.
///
/// Хранятся **пики**, а не средние: пик честнее отвечает на единственный вопрос, который здесь
/// задают, — «звучало ли тут хоть что-нибудь». Тихая фраза на фоне шума даёт заметный пик и
/// среднее, почти неотличимое от паузы.
nonisolated struct AudioLoudnessMap: Equatable, Sendable {
    /// Пиковая амплитуда каждого окна, подряд от начала записи.
    let peaks: [Float]

    /// Длина одного окна.
    let windowLength: TimeInterval

    /// Сколько звука в записи. За этой границей у файла ничего нет — что бы модель ни сказала.
    var duration: TimeInterval { Double(peaks.count) * windowLength }

    /// Окно в 50 мс: короче слога, поэтому паузу между словами оно не размывает, и достаточно
    /// длинное, чтобы карта часового разговора осталась в семидесяти тысячах чисел.
    static let defaultWindowLength: TimeInterval = 0.05

    /// Строит карту по сэмплам моно-потока.
    static func make(
        samples: [Float],
        sampleRate: Double,
        windowLength: TimeInterval = defaultWindowLength
    ) -> AudioLoudnessMap {
        guard sampleRate > 0, windowLength > 0, !samples.isEmpty else {
            return AudioLoudnessMap(peaks: [], windowLength: windowLength)
        }

        let windowSize = max(1, Int(sampleRate * windowLength))
        var peaks: [Float] = []
        peaks.reserveCapacity(samples.count / windowSize + 1)

        var index = 0
        while index < samples.count {
            let end = min(index + windowSize, samples.count)
            var peak: Float = 0
            for position in index..<end {
                peak = max(peak, abs(samples[position]))
            }
            peaks.append(peak)
            index = end
        }
        return AudioLoudnessMap(peaks: peaks, windowLength: windowLength)
    }

    /// Сколько всего в записи звука громче порога.
    ///
    /// Нужно, чтобы отличить «модель промолчала, потому что молчала запись» от «модель
    /// промолчала, хотя человек говорил»: во втором случае пустой ответ — сбой, а не итог.
    func loudDuration(above threshold: Float) -> TimeInterval {
        Double(peaks.filter { $0 >= threshold }.count) * windowLength
    }

    /// Самый громкий звук на отрезке. Ноль — отрезок целиком за пределами записи.
    func peak(from startTime: TimeInterval, to endTime: TimeInterval) -> Float {
        guard !peaks.isEmpty, endTime > startTime else { return 0 }

        let first = max(0, Int(startTime / windowLength))
        let last = min(peaks.count - 1, Int((endTime - .ulpOfOne) / windowLength))
        guard first <= last, first < peaks.count else { return 0 }

        return peaks[first...last].max() ?? 0
    }
}

/// Отсев реплик, за которыми нет звука.
///
/// **Зачем это нужно.** Whisper декодирует запись окнами по тридцать секунд и добивает нулями
/// последнее, неполное. На этой тишине модель продолжает генерировать текст — и выдаёт то, чем
/// были заполнены паузы в её обучающих данных: подписи переводчиков и концовки роликов. Полем
/// 2026-08-29 запись созвона закончилась репликой «Субтитры сделал DimaTorzok» на 27-й секунде
/// файла, в котором звука было 14,5 секунды, а вторая дорожка той же записи дописала
/// «Продолжение следует…» на 37-й.
///
/// Это свойство модели, а не наша ошибка: убрать его настройками декодирования нельзя, зато
/// можно спросить у самой записи, звучало ли что-нибудь в тот момент. Ответ «там была тишина»
/// не оставляет реплике оснований.
///
/// **Почему признаков ровно два и оба грубые.** Отсев работает против модели, и цена ошибки
/// несимметрична: выдуманная строка — досадная мелочь, потерянная реплика человека — испорченная
/// стенограмма. Поэтому вычёркивается только то, за чем звука нет **совсем**: реплика вне
/// записи и реплика на тишине. Тихая, неразборчивая, забитая шумом речь остаётся.
nonisolated enum HallucinatedSegmentLogic {
    /// Ниже какого пика отрезок считается тишиной.
    ///
    /// 0,002 — это −54 дБ, примерно на порядок ниже дыхания в микрофон и на два порядка ниже
    /// речи. Всё, что человек произнёс хоть как-нибудь, этот порог переходит; шум комнаты в
    /// записи с микрофона держится около −45 дБ и тоже переходит его — то есть на живой паузе
    /// реального микрофона отсев не срабатывает вовсе. Он рассчитан на цифровой ноль: паддинг
    /// окна модели и молчащую дорожку тапа, где звука не было физически.
    static let silenceThreshold: Float = 0.002

    /// Оставляет только те сегменты, за которыми в записи есть звук.
    ///
    /// - Parameters:
    ///   - segments: то, что вернула модель.
    ///   - loudness: карта громкости **исходной** записи.
    /// - Returns: сегменты в прежнем порядке, без выдуманных на тишине.
    ///
    /// Пустая карта (запись не удалось прочитать) означает «сказать нечего» — тогда возвращается
    /// всё как есть: молча вычеркнуть стенограмму целиком из-за неудачного чтения файла было бы
    /// хуже любой галлюцинации.
    static func filter(_ segments: [Segment], loudness: AudioLoudnessMap) -> [Segment] {
        guard !loudness.peaks.isEmpty else { return segments }

        return segments.filter { segment in
            // Сегмент целиком за концом записи — самый чистый случай: там нет не только звука,
            // там нет файла. Именно так приходят обе галлюцинации, пойманные полем.
            guard segment.startTime < loudness.duration else { return false }
            return loudness.peak(from: segment.startTime, to: segment.endTime) >= silenceThreshold
        }
    }

    /// Чистит расшифровку целиком — и сегменты, и текст.
    ///
    /// Текст пересобирается из уцелевших сегментов, а не остаётся прежним: он и есть то, что
    /// человек копирует и читает, и выдуманная строка в нём — ровно та беда, ради которой всё
    /// это написано. Расшифровка без сегментов (движок не отдал таймкодов) не трогается: сказать
    /// про такой текст, где в нём тишина, нечем.
    static func cleaned(_ transcript: Transcript, loudness: AudioLoudnessMap) -> Transcript {
        guard !transcript.segments.isEmpty, !loudness.peaks.isEmpty else { return transcript }

        let kept = filter(transcript.segments, loudness: loudness)
        guard kept.count != transcript.segments.count else { return transcript }

        return Transcript(text: text(from: kept), segments: kept)
    }

    /// То же для расшифровки сэмплов, уже лежащих в памяти, — путь диктовки.
    ///
    /// Отдельным входом, чтобы вызывающему не пришлось разворачивать построение карты у себя:
    /// решение «чем считается тишина» обязано жить здесь одним куском.
    static func cleaned(_ transcript: Transcript, samples: [Float], sampleRate: Double) -> Transcript {
        cleaned(transcript, loudness: AudioLoudnessMap.make(samples: samples, sampleRate: sampleRate))
    }

    /// Собирает текст из сегментов.
    ///
    /// Движки отдают сегменты по-разному: у одних в тексте уже есть ведущий пробел («\u{0020}да»),
    /// у других — куски слов без пробелов вовсе. Поэтому склейка идёт встык, а лишние пробелы по
    /// краям снимаются: правило «где кончается слово» живёт в `WordTimingLogic` и второй его
    /// копии здесь быть не должно.
    private static func text(from segments: [Segment]) -> String {
        segments
            .map(\.text)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
