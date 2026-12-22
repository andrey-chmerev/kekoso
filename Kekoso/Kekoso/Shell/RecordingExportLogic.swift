//
//  RecordingExportLogic.swift
//  Kekoso
//

import Foundation

/// Превращение ленты реплик созвона в текст для буфера обмена и в файлы txt/srt/vtt.
///
/// Сериализаторы берутся готовые (`SubtitleSerializer`) — второго формата субтитров в проекте не
/// заводится. Здесь только то, чего у файловой расшифровки нет и быть не может: **метка стороны
/// разговора**. Без неё стенограмма созвона превращается в сплошной монолог, в котором не
/// разобрать, кто что сказал, — то есть теряет ровно то, ради чего пишутся две дорожки.
nonisolated enum RecordingExportLogic {
    /// Реплики ленты в виде субтитровых реплик — по одной на строку ленты.
    ///
    /// Пересборка через `SubtitleLogic.cues` здесь была бы ошибкой: та группирует **слова** по
    /// правилам читаемости и не знает про стороны, поэтому склеила бы конец фразы одного
    /// собеседника с началом фразы другого в одну реплику.
    static func cues(from recording: CallRecording) -> [SubtitleLogic.Cue] {
        recording.lines.map { line in
            SubtitleLogic.Cue(
                lines: ["\(line.speakerLabel): \(line.text)"],
                start: line.startTime,
                end: line.endTime,
                violations: []
            )
        }
    }

    /// Стенограмма в выбранном формате.
    static func text(for recording: CallRecording, format: TranscriptExportLogic.Format) -> String {
        let cueList = cues(from: recording)
        switch format {
        case .txt:
            return plainText(for: recording)
        case .srt:
            return SubtitleSerializer.srt(from: cueList)
        case .vtt:
            return SubtitleSerializer.vtt(from: cueList)
        }
    }

    /// Текст для буфера обмена: по реплике на строку, каждая — с именем стороны.
    static func plainText(for recording: CallRecording) -> String {
        recording.lines
            .map { "\($0.speakerLabel): \($0.text)" }
            .joined(separator: "\n")
    }

    /// Имя файла по умолчанию: дата и время созвона, а не идентификатор папки.
    ///
    /// `Call recording 2026-08-28 14-05.srt` — человек найдёт этот файл в загрузках через месяц;
    /// `6C3E1B62-….srt` он не найдёт никогда.
    static func defaultFileName(
        for recording: CallRecording,
        format: TranscriptExportLogic.Format,
        locale: Locale = Locale(identifier: "en_US_POSIX")
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        // Двоеточия в имени файла на macOS Finder показывает как «/» — время пишется через дефис.
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        return Localized.text("Call recording \(formatter.string(from: recording.startedAt))")
            + ".\(format.fileExtension)"
    }

    /// Есть ли что выгружать. Пустая лента — законный исход (весь созвон промолчали), и
    /// предлагать для неё выгрузку значило бы отдать человеку пустой файл.
    static func hasContent(_ recording: CallRecording) -> Bool {
        !recording.lines.isEmpty
    }
}
