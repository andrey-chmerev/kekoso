//
//  TranscriptExportLogic.swift
//  Kekoso
//

import Foundation

/// Чистая логика выгрузки готовой расшифровки из раздела `Transcribe` (R15): текст в
/// выбранном формате и имя файла по умолчанию для `NSSavePanel`.
///
/// Сама сериализация не переизобретается — `SubtitleSerializer` (Task 8) уже даёт TXT/SRT/VTT
/// из реплик (`SubtitleLogic.Cue`); здесь только путь от готовой записи `FileTranscriptRecord`
/// до этих реплик. `FileTranscriptRecord.segments` совпадает по форме с ASR `Segment` (текст +
/// границы токена, см. doc-комментарий `FileTranscriptSegment`) — тот же путь склейки, что был
/// бы для живых субтитров: `WordTimingLogic.words` → `SubtitleLogic.cues`.
///
/// `nonisolated`: чистые функции без побочных эффектов и без обращения к диску — сам показ
/// `NSSavePanel` и запись файла остаются во `TranscribeView`.
nonisolated enum TranscriptExportLogic {
    /// Формат выгрузки — расширение файла от него не отделить: `NSSavePanel` формирует имя
    /// файла по умолчанию именно с этим расширением.
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case txt
        case srt
        case vtt

        var id: String { rawValue }

        /// Совпадает с сырым значением намеренно — оба формата, и код, и расширение на диске,
        /// устроены одинаково просто.
        var fileExtension: String { rawValue }

        /// Название формата для меню выгрузки — короткое, с расширением в скобках.
        var menuTitle: String {
            switch self {
            case .txt: return Localized.text("Plain Text (.txt)")
            case .srt: return Localized.text("SubRip (.srt)")
            case .vtt: return Localized.text("WebVTT (.vtt)")
            }
        }
    }

    /// Готовые реплики записи — путь склейки, приготовленный субтитрам Task 4/Task 6:
    /// `FileTranscriptSegment` совпадает по форме с ASR `Segment`, здесь только перекладка
    /// типов, без повторной логики группировки.
    static func cues(from record: FileTranscriptRecord) -> [SubtitleLogic.Cue] {
        SpeakerLogic.runs(record.segments).flatMap { group in
            let tokens = group.map { Segment(text: $0.text, startTime: $0.startTime, endTime: $0.endTime) }
            let cues = SubtitleLogic.cues(from: WordTimingLogic.words(from: tokens))
            guard let number = group.first?.speaker else { return cues }
            let label = group.first?.speakerName ?? SpeakerLogic.label(number)
            return cues.map { cue in
                var lines = cue.lines
                if !lines.isEmpty { lines[0] = label + ": " + lines[0] }
                return SubtitleLogic.Cue(lines: lines, start: cue.start, end: cue.end, violations: cue.violations)
            }
        }
    }

    /// Текст выгрузки в выбранном формате.
    ///
    /// TXT — особый случай: если у записи нет сегментов (например, расшифровка без единого
    /// распознанного слова), реплик собрать не из чего, и выгружается сырой `record.text`
    /// целиком, а не пустой файл. У SRT/VTT такой подмены нет: без таймкодов реплику не
    /// построить, оба формата тогда честно дают пустой результат (VTT — только заголовок),
    /// а не выдумывают тайминги.
    static func text(for record: FileTranscriptRecord, format: Format) -> String {
        if format == .txt && record.segments.contains(where: { $0.speaker != nil }) { return record.dialogue }
        let cueList = cues(from: record)
        switch format {
        case .txt:
            return cueList.isEmpty ? record.text : SubtitleSerializer.txt(from: cueList)
        case .srt:
            return SubtitleSerializer.srt(from: cueList)
        case .vtt:
            return SubtitleSerializer.vtt(from: cueList)
        }
    }

    /// Имя файла по умолчанию для `NSSavePanel` — исходное имя файла с новым расширением.
    ///
    /// Источник-ссылка (`.link`) не несёт исходного имени файла вовсе: `lastPathComponent`
    /// ссылки YouTube — это хвост пути запроса (например, `watch`), а не название видео, и
    /// показывать его как имя файла было бы вводящей в заблуждение выдумкой. Вместо этого —
    /// постоянное имя `Transcript`, тот же выбор, что `TranscribeViewLogic.displayName` уже
    /// делает для строки очереди: ссылка показывается целиком (`absoluteString`), а не куском
    /// пути, который ничего не говорит о содержимом.
    static func defaultFileName(for source: JobSource, format: Format) -> String {
        switch source {
        case .file(let url):
            return url.deletingPathExtension().lastPathComponent + "." + format.fileExtension
        case .link:
            return Localized.text("Transcript") + ".\(format.fileExtension)"
        case .recording(_, let track, _):
            // Имя дорожки, а не имя файла с диска: `system.m4a` в папке загрузок ничего не
            // объяснит, а «Call recording — Others» объяснит.
            return Localized.text("Call recording — \(track.speakerLabel)") + ".\(format.fileExtension)"
        }
    }

    // MARK: - Поиск записи по источнику задачи

    /// Находит в хранилище запись расшифровки для источника задачи очереди — по совпадению
    /// источника, а не `id` (запись и задача — разные жизненные циклы, `id` между ними не
    /// общий, см. doc-комментарий `JobSource` в `Core/TranscriptionJob.swift`). Последняя по
    /// порядку запись с совпадающим источником, а не первая: при повторной постановке того же
    /// файла (не дубль в очереди, а расшифровка заново после чистки истории) актуальна свежая.
    ///
    /// `nil` — расшифровки этого источника в хранилище ещё нет; для задачи в состоянии `.done`
    /// такого не бывает в нормальной работе (очередь пишет запись до перехода в `.done`), но
    /// вызывающая сторона не полагается на этот факт молча — `nil` она показывает сообщением.
    static func record(for source: JobSource, in records: [FileTranscriptRecord]) -> FileTranscriptRecord? {
        let target = storedSource(for: source)
        return records.last { $0.source == target }
    }

    /// Источник задачи в форме, в которой его пишет хранилище (`TranscriptionQueue.save`,
    /// `Core/TranscriptionQueue.swift`) — та же перекладка `URL` → строка пути, что и там,
    /// продублированная здесь намеренно: тип `TranscriptionQueue` не выставляет её наружу,
    /// а заводить ради одной строки отдельный протокол — усложнение не по задаче.
    static func storedSource(for source: JobSource) -> FileTranscriptSource {
        switch source {
        case .file(let url): return .file(path: url.path)
        case .link(let url): return .link(url: url.absoluteString)
        case .recording(_, _, let url): return .file(path: url.path)
        }
    }
}

nonisolated extension TranscriptExportLogic {
    /// Названия из записи накладываются только на представление её системной дорожки.
    /// При изменении имени не переписываем всю историю файлов и не теряем таймкоды.
    static func load(_ source: JobSource, store: FileTranscriptStoring,
                     calls: RecordingStoring?) async throws -> FileTranscriptRecord? {
        guard let record = try store.latest(for: storedSource(for: source)) else { return nil }
        guard let id = source.speakerRecordingID, let call = try calls?.read(id: id),
              call.state == .ready else { return record }
        let lines = call.lines.filter { $0.track == .system }
        guard lines.contains(where: { $0.speaker != nil }),
              lines.map(\.text).joined().filter({ !$0.isWhitespace }) ==
                record.segments.map(\.text).joined().filter({ !$0.isWhitespace }) else { return record }
        var segments = record.segments
        let tokens = segments.map { Segment(text: $0.text, startTime: $0.startTime, endTime: $0.endTime) }
        var index = 0
        for word in WordTimingLogic.wordSpans(in: tokens) {
            let middle = (word.startTime + word.endTime) / 2
            while index < lines.count && lines[index].endTime < middle { index += 1 }
            guard index < lines.count, lines[index].startTime <= middle else { continue }
            for position in word.tokenRange {
                segments[position].speaker = lines[index].speaker
                segments[position].speakerName = lines[index].speakerName
            }
        }
        return FileTranscriptRecord(id: record.id, date: record.date, source: record.source, duration: record.duration,
                                    language: record.language, text: record.text, segments: segments)
    }
}
