//
//  MCPHistoryPayload.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Ответы четырёх инструментов чтения истории — текст для модели и `structuredContent` для кода,
/// собранные из уже отобранных записей.
///
/// Отдельный чистый тип, а не методы внутри `@MainActor`-обработчика: форма ответа — то, что
/// агент увидит буквально, и она обязана проверяться тестом без хранилищ, сокета и главного
/// актора. Обработчик (`MCPHistoryTools`) остаётся тонким: гейт, разбор аргументов, чтение диска.
///
/// Два представления собираются **из одних и тех же данных в одном месте** намеренно: разъехаться
/// они могут только здесь, а не между двумя файлами, которые правят по очереди.
nonisolated enum MCPHistoryPayload {
    /// Готовый ответ инструмента: что показать модели и что отдать коду.
    struct Payload: Equatable {
        let text: String
        let structured: MCPValue
    }

    // MARK: - history_list

    static func history(
        entries: [TranscriptRecord],
        totalCount: Int
    ) -> Payload {
        let values = entries.map { record -> MCPValue in
            let outcome = MCPHistoryLogic.outcome(record.outcome)
            var fields: [String: MCPValue] = [
                "id": .string(record.id.uuidString),
                "date": .string(MCPHistoryLogic.timestamp(record.date)),
                "text": .string(record.text),
                "outcome": .string(outcome.name)
            ]
            if let reason = outcome.failureReason { fields["failureReason"] = .string(reason) }
            if let application = record.targetApplication { fields["targetApplication"] = .string(application) }
            if let duration = record.duration { fields["duration"] = .double(duration) }
            // Оригинал и трасса перевода — только у переведённых записей (research.md, Research
            // Flags [plan]: без перевода поле пусто и в JSON Lines его нет — не раздувать размер
            // ответа для подавляющего большинства обычных диктовок).
            if let originalText = record.originalText { fields["originalText"] = .string(originalText) }
            if let translation = record.translation { fields["translation"] = translationObject(translation) }
            return .object(fields)
        }

        let lines = entries.map { record -> String in
            let outcome = MCPHistoryLogic.outcome(record.outcome)
            var marks = [outcome.name]
            if let application = record.targetApplication { marks.append(application) }
            if let reason = outcome.failureReason { marks.append(reason) }
            if let translation = record.translation { marks.append(translationMark(translation)) }
            return "- \(MCPHistoryLogic.timestamp(record.date)) [\(marks.joined(separator: ", "))]\n  " +
                record.text
        }

        return payload(
            lines: lines,
            emptyText: "No dictations match this window.",
            countsText: countsText(returned: entries.count, total: totalCount, noun: "dictation"),
            structured: .object([
                "entries": .array(values),
                "returnedCount": .int(entries.count),
                "totalCount": .int(totalCount)
            ]),
            truncationHint: "Narrow the window with since/until, or lower limit."
        )
    }

    // MARK: - transcripts_list

    /// Сводки расшифровок файлов и ссылок: превью вместо текста, потому что одна расшифровка
    /// бывает длиннее всего ответа целиком (см. описание инструмента в каталоге).
    static func transcripts(
        entries: [FileTranscriptRecord],
        totalCount: Int
    ) -> Payload {
        let values = entries.map { record in summary(of: record) }
        let lines = entries.map { record -> String in
            let source = MCPHistoryLogic.source(record.source)
            return "- \(MCPHistoryLogic.timestamp(record.date)) [\(source.kind): \(source.value)]\n  " +
                MCPHistoryLogic.preview(record.text) + "\n  id: \(record.id.uuidString)"
        }

        return payload(
            lines: lines,
            emptyText: "No file or link transcripts match this window.",
            countsText: countsText(returned: entries.count, total: totalCount, noun: "transcript"),
            structured: .object([
                "entries": .array(values),
                "returnedCount": .int(entries.count),
                "totalCount": .int(totalCount)
            ]),
            truncationHint: "Narrow the window with since/until, or lower limit."
        )
    }

    /// Одна расшифровка целиком — тот же список из одного элемента, что и в сводках, чтобы
    /// агенту не приходилось разбирать две разные формы ответа одного инструмента.
    static func transcript(_ record: FileTranscriptRecord) -> Payload {
        var fields = summaryFields(of: record)
        let text = record.dialogue
        fields["text"] = .string(text)
        fields["segments"] = .array(record.segments.map(\.mcpValue))
        if text != record.text { fields["plainText"] = .string(record.text) }

        let source = MCPHistoryLogic.source(record.source)
        let header = "\(MCPHistoryLogic.timestamp(record.date)) [\(source.kind): \(source.value)]"
        let shaped = MCPHistoryLogic.shape(
            text: header + "\n\n" + text,
            hint: "The whole transcript is in Kekoso's Transcribe section."
        )

        return Payload(
            text: shaped.text,
            structured: .object([
                "entries": .array([.object(fields)]),
                "returnedCount": .int(1),
                "totalCount": .int(1)
            ])
        )
    }

    private static func summary(of record: FileTranscriptRecord) -> MCPValue {
        .object(summaryFields(of: record))
    }

    private static func summaryFields(of record: FileTranscriptRecord) -> [String: MCPValue] {
        let source = MCPHistoryLogic.source(record.source)
        var fields: [String: MCPValue] = [
            "id": .string(record.id.uuidString),
            "date": .string(MCPHistoryLogic.timestamp(record.date)),
            "source": .object(["kind": .string(source.kind), "value": .string(source.value)]),
            "duration": .double(record.duration),
            "characterCount": .int(record.text.count),
            "preview": .string(MCPHistoryLogic.preview(record.text))
        ]
        if let language = record.language { fields["language"] = .string(language) }
        return fields
    }

    // MARK: - recordings_list

    static func recordings(
        entries: [CallRecording],
        totalCount: Int
    ) -> Payload {
        let values = entries.map { recording -> MCPValue in
            let state = MCPHistoryLogic.state(recording.state)
            var fields: [String: MCPValue] = [
                "id": .string(recording.id.uuidString),
                "startedAt": .string(MCPHistoryLogic.timestamp(recording.startedAt)),
                "duration": .double(recording.duration),
                "state": .string(state.name),
                "lineCount": .int(recording.lines.count),
                "preview": .string(MCPHistoryLogic.preview(RecordingExportLogic.plainText(for: recording)))
            ]
            if let progress = state.progress { fields["progress"] = .double(progress) }
            if let reason = state.failureReason { fields["failureReason"] = .string(reason) }
            if let language = recording.language { fields["language"] = .string(language) }
            return .object(fields)
        }

        let lines = entries.map { recording -> String in
            let state = MCPHistoryLogic.state(recording.state)
            return "- \(MCPHistoryLogic.timestamp(recording.startedAt)) " +
                "[\(state.name), \(Int(recording.duration.rounded()))s, \(recording.lines.count) turns]\n  " +
                MCPHistoryLogic.preview(RecordingExportLogic.plainText(for: recording)) + "\n  " +
                "id: \(recording.id.uuidString)"
        }

        return payload(
            lines: lines,
            emptyText: "No call recordings match this window.",
            countsText: countsText(returned: entries.count, total: totalCount, noun: "recording"),
            structured: .object([
                "recordings": .array(values),
                "returnedCount": .int(entries.count),
                "totalCount": .int(totalCount)
            ]),
            truncationHint: "Narrow the window with since/until, or lower limit."
        )
    }

    // MARK: - recording_get

    /// Стенограмма одного созвона. Текст берётся у `RecordingExportLogic.plainText` — того же
    /// форматирования, которое человек получает кнопкой «копировать» в разделе Recordings:
    /// второй формы стенограммы в проекте не заводится, иначе агент и человек однажды увидели
    /// бы один и тот же созвон по-разному.
    static func recording(_ recording: CallRecording) -> Payload {
        let state = MCPHistoryLogic.state(recording.state)
        var fields: [String: MCPValue] = [
            "id": .string(recording.id.uuidString),
            "startedAt": .string(MCPHistoryLogic.timestamp(recording.startedAt)),
            "duration": .double(recording.duration),
            "state": .string(state.name),
            "text": .string(RecordingExportLogic.plainText(for: recording)),
            "lines": .array(recording.lines.map { line in
                var item: [String: MCPValue] = [
                    "track": .string(line.track.rawValue),
                    "speaker": .string(line.speakerLabel),
                    "text": .string(line.text),
                    "startTime": .double(line.startTime),
                    "endTime": .double(line.endTime)
                ]
                if let number = line.speaker { item["speakerID"] = .int(number) }
                return .object(item)
            })
        ]
        if let language = recording.language { fields["language"] = .string(language) }

        let body = RecordingExportLogic.plainText(for: recording)
        let header = "\(MCPHistoryLogic.timestamp(recording.startedAt)) " +
            "[\(state.name), \(Int(recording.duration.rounded()))s]"
        // Пустая лента — законный исход (весь созвон промолчали) и одновременно нормальное
        // состояние до конца распознавания; сказать об этом прямо честнее, чем отдать пустой
        // текст, который агент прочитает как сбой.
        let text = body.isEmpty
            ? header + "\n\nThis recording has no transcript lines" +
                (recording.state.isInProgress ? " yet — it is still being processed." : ".")
            : header + "\n\n" + body

        let shaped = MCPHistoryLogic.shape(
            text: text,
            hint: "The whole transcript is in Kekoso's Recordings section."
        )
        return Payload(text: shaped.text, structured: .object(fields))
    }

    // MARK: - Перевод (R20)

    /// Трасса перевода в `structuredContent`: код-цель всегда, остальное — только когда пришло
    /// (`modelID`/`cost` пусты при сбое, `failureReason` пуст при успехе — см. `TranslationTrace`).
    private static func translationObject(_ trace: TranslationTrace) -> MCPValue {
        var fields: [String: MCPValue] = ["targetLanguage": .string(trace.targetLanguage)]
        if let modelID = trace.modelID { fields["modelID"] = .string(modelID) }
        if let cost = trace.cost { fields["cost"] = .double(cost) }
        if let failureReason = trace.failureReason { fields["failureReason"] = .string(failureReason) }
        return .object(fields)
    }

    /// Пометка в текстовой строке ответа — то же решение (успех/сбой), что и `translationObject`,
    /// но в виде, который агент читает без разбора JSON.
    private static func translationMark(_ trace: TranslationTrace) -> String {
        guard trace.failureReason == nil, let modelID = trace.modelID else {
            return "translation failed"
        }
        return "translated: \(modelID)"
    }

    // MARK: - Общее

    /// Сводка «сколько отдали из скольких» — первая строка каждого списка. Стоит именно первой:
    /// модель читает ответ сверху, и знать, что перед ней срез, ей нужно до того, как она начнёт
    /// делать выводы по записям.
    private static func countsText(returned: Int, total: Int, noun: String) -> String {
        let plural = returned == 1 ? noun : noun + "s"
        guard total > returned else { return "\(returned) \(plural)." }
        return "\(returned) of \(total) \(noun)s — newest first; the rest fall outside the limit."
    }

    private static func payload(
        lines: [String],
        emptyText: String,
        countsText: String,
        structured: MCPValue,
        truncationHint: String
    ) -> Payload {
        guard !lines.isEmpty else {
            return Payload(text: emptyText, structured: structured)
        }
        let shaped = MCPHistoryLogic.shape(
            text: countsText + "\n\n" + lines.joined(separator: "\n"),
            hint: truncationHint
        )
        return Payload(text: shaped.text, structured: structured)
    }
}

nonisolated extension FileTranscriptSegment {
    var mcpValue: MCPValue {
        var fields: [String: MCPValue] = [
            "text": .string(text),
            "startTime": .double(startTime),
            "endTime": .double(endTime)
        ]
        if let speaker {
            fields["speakerID"] = .int(speaker)
            fields["speaker"] = .string(SpeakerLogic.label(speaker))
        }
        return .object(fields)
    }
}
