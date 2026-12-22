//
//  SubtitleSerializer.swift
//  Kekoso
//

import Foundation

/// Сериализация уже собранных реплик (`SubtitleLogic.Cue`) в готовые файлы TXT, SRT и VTT (R15).
///
/// Вход — реплики, а не сырой текст: разбиение на строки и границы показа уже посчитаны
/// `SubtitleLogic`, здесь только форматирование. `TextPostProcessor` к результату сознательно
/// не применяется — он схлопывает переводы строк пробелом (`Core/TextPostProcessor.swift:28-32`),
/// а перевод строки внутри реплики SRT/VTT значим (вторая строка титра). Это тот же дословный
/// verbatim-текст, что и в `Cue.lines`, и он не редактируется — только эскейпится там, где
/// формат того требует.
///
/// `nonisolated`: чистая функция форматирования, как `SubtitleLogic`, из которого приходит `Cue`.
nonisolated enum SubtitleSerializer {
    /// Реплика с текстом и границами показа — тот же тип, что отдаёт `SubtitleLogic`.
    typealias Cue = SubtitleLogic.Cue

    /// Плоский текст расшифровки без таймкодов: строки реплики, разведённые для читаемости на
    /// экране, склеиваются обратно пробелом (перенос в `Cue.lines` идёт только по границам слов
    /// — потерь при склейке нет), реплики разделяются переводом строки.
    static func txt(from cues: [Cue]) -> String {
        cues.map { $0.lines.joined(separator: " ") }.joined(separator: "\n")
    }

    /// SubRip: блоки нумеруются с 1, таймкод `HH:MM:SS,mmm` через запятую, блоки разделены
    /// пустой строкой (AC14). Часы всегда двузначные — так требует формат, а не потому что
    /// длительность обычно укладывается в 99 часов.
    static func srt(from cues: [Cue]) -> String {
        cues.enumerated().map { index, cue in
            let timing = "\(timecode(cue.start, separator: ",")) --> \(timecode(cue.end, separator: ","))"
            let text = cue.lines.map(sanitizeArrow).joined(separator: "\n")
            return "\(index + 1)\n\(timing)\n\(text)"
        }.joined(separator: "\n\n")
    }

    /// WebVTT: файл начинается с `WEBVTT` и пустой строки (обязательная сигнатура формата),
    /// таймкод `HH:MM:SS.mmm` через точку, часы указаны всегда (AC15). Кроме нейтрализации
    /// `-->` (общей с SRT) `&` и `<` экранируются — WebVTT читает текст реплики как HTML-подобную
    /// разметку, и не экранированный `<` может быть принят за открывающий тег.
    static func vtt(from cues: [Cue]) -> String {
        let body = cues.map { cue in
            let timing = "\(timecode(cue.start, separator: ".")) --> \(timecode(cue.end, separator: "."))"
            let text = cue.lines.map(sanitizeForVTT).joined(separator: "\n")
            return "\(timing)\n\(text)"
        }.joined(separator: "\n\n")

        return "WEBVTT\n\n" + body
    }

    // MARK: - Обезвреживание разделителя таймкода

    /// `-->` — разделитель таймкода в обоих форматах; встретившись внутри текста реплики (не в
    /// строке таймкода), он не ломает парсер, но выглядит как разрыв формата и пользователи его
    /// репортят как баг. Заменяем на визуально равнозначную стрелку, а не вырезаем — дословность
    /// важнее (research.md Pitfall 21/22 про то же принцип для CPS и постобработки), AC16.
    private static func sanitizeArrow(_ text: String) -> String {
        text.replacingOccurrences(of: "-->", with: "→")
    }

    /// Экранирование VTT-текста: сначала обезвреживаем `-->` (AC16), затем экранируем `&` и
    /// `<` (AC15) — в этом порядке, потому что сама подстановка `&amp;`/`&lt;` не содержит `-->`
    /// и не требует повторного прохода, а обратный порядок исковеркал бы уже вставленные сущности
    /// (экранировав `&` в `&lt;`).
    private static func sanitizeForVTT(_ text: String) -> String {
        sanitizeArrow(text)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    // MARK: - Таймкод

    /// Форматирует секунды в `HH:MM:SS<separator>mmm`. Без `String(format:)` — ручное деление и
    /// паддинг нулями, чтобы не зависеть от `%@`-бриджинга NSString и не тянуть за собой лишние
    /// предупреждения линтера на формат-строки.
    private static func timecode(_ time: TimeInterval, separator: String) -> String {
        let totalMilliseconds = Int((max(time, 0) * 1000).rounded())
        let milliseconds = totalMilliseconds % 1000
        let totalSeconds = totalMilliseconds / 1000
        let seconds = totalSeconds % 60
        let totalMinutes = totalSeconds / 60
        let minutes = totalMinutes % 60
        let hours = totalMinutes / 60

        let clock = "\(pad(hours, to: 2)):\(pad(minutes, to: 2)):\(pad(seconds, to: 2))"
        return "\(clock)\(separator)\(pad(milliseconds, to: 3))"
    }

    private static func pad(_ value: Int, to width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}
