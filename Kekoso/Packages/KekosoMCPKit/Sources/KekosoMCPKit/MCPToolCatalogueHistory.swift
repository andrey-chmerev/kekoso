//
//  MCPToolCatalogueHistory.swift
//  KekosoMCPKit
//

import Foundation

// MARK: - history_list, transcripts_list, recordings_list, recording_get

/// Четыре инструмента чтения того, что Kekoso уже записал на диск: продиктованное
/// (`history.jsonl`), расшифровки файлов и ссылок (`file-transcripts.jsonl`) и записи созвонов
/// (`Recordings/`). Три хранилища — три инструмента списка, а не один общий с полем «источник»:
/// у записей разная форма (у диктовки есть исход вставки и целевое приложение, у расшифровки —
/// источник и сегменты, у созвона — стороны разговора), и общий список отдавал бы агенту
/// объект, у которого половина полей всегда пуста.
///
/// **Окно выборки одинаково у всех трёх списков** (`limit`, `since`, `until`) — заведено ниже
/// один раз: три разных способа сказать «последние двадцать записей за август» означали бы, что
/// агент, научившийся одному списку, заново разбирается со вторым.
extension MCPToolCatalogue {
    /// Приписка про тумблер — в описании каждого из четырёх инструментов. Без неё отказ по
    /// выключенному тумблеру выглядит для агента поломкой сервера, и он либо повторяет вызов,
    /// либо бросает задачу; с ней у него есть ровно один осмысленный ход — попросить человека
    /// включить настройку.
    static let historyAccessNote =
        " Reading what the user has dictated and recorded is off by default: they turn " +
        "\"Let agents read your history and recordings\" on in Kekoso's MCP settings. Until " +
        "they do, this tool refuses every call — that refusal is a deliberate answer, not a " +
        "failure, so ask the user to turn the setting on instead of retrying."

    static var limitProperty: MCPSchema {
        .primitive(
            "integer",
            description: "How many entries to return, newest first. Defaults to 50; the " +
                "maximum is 500. Entries outside the limit are not lost — narrow the window " +
                "with since/until, or ask for more."
        )
    }

    static var sinceProperty: MCPSchema {
        .primitive(
            "string",
            description: "Only return entries at or after this moment. ISO 8601 — either a " +
                "full timestamp (\"2026-08-30T14:05:00Z\") or a plain date (\"2026-08-30\", " +
                "read as local midnight)."
        )
    }

    static var untilProperty: MCPSchema {
        .primitive(
            "string",
            description: "Only return entries at or before this moment. Same format as since."
        )
    }

    /// Общая схема выхода всех трёх списков: сам список плюс два счётчика — сколько записей
    /// вернули и сколько всего подошло под окно. Без второго числа агент не может отличить
    /// «это вся история» от «это первые 50 из 900» и делает выводы по срезу, считая его полным.
    ///
    /// Собрана функцией, а не выражением по месту в каждом инструменте: три списка обязаны
    /// объявлять счётчики одинаково, иначе агент, разобравший один ответ, спотыкается на втором.
    static func listOutputSchema(key: String, item: MCPSchema) -> MCPSchema {
        var properties: [String: MCPSchema] = [
            key: arraySchema(of: item),
            "returnedCount": .primitive("integer", description: "How many entries this call returned.")
        ]
        properties["totalCount"] = .primitive(
            "integer",
            description: "How many entries matched since/until in total, before the limit was " +
                "applied. Larger than returnedCount means the window was truncated."
        )
        return .object(properties: properties)
    }

    static let historyListTool = MCPTool(
        name: "history_list",
        description: "List what the user dictated with Kekoso's hotkey — newest first — " +
            "together with whether Kekoso managed to paste each dictation into the app they " +
            "were typing in. This is the record of live dictation, not of transcribed files " +
            "(transcripts_list) or recorded calls (recordings_list). Useful for reviewing how " +
            "recognition actually behaved: recurring mis-hearings of names, jargon or acronyms " +
            "seen here are exactly what vocabulary_add rules are for. Read-only: does not " +
            "change or delete anything." + historyAccessNote,
        inputSchema: .object(properties: [
            "limit": limitProperty,
            "since": sinceProperty,
            "until": untilProperty
        ]),
        outputSchema: listOutputSchema(key: "entries", item: .object(properties: [
            "id": .primitive("string"),
            "date": .primitive("string", description: "When it was dictated, ISO 8601."),
            "text": .primitive(
                "string",
                description: "The dictated text after Kekoso's post-processing and " +
                    "vocabulary rules — what was actually pasted, not the raw model output."
            ),
            "outcome": .primitive(
                "string",
                description: "One of: delivered, notDelivered, pending. \"notDelivered\" " +
                    "means the text was recognized but never reached the target app."
            ),
            "failureReason": .primitive(
                "string",
                description: "Why delivery failed. Present only when outcome is notDelivered."
            ),
            "targetApplication": .primitive(
                "string",
                description: "The app the text was aimed at, when Kekoso knew it."
            ),
            "duration": .primitive(
                "number",
                description: "How long the person spoke, in seconds. Absent on entries " +
                    "written before Kekoso started recording it."
            )
        ])),
        annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, openWorldHint: false)
    )

    /// `id` живёт в том же инструменте, а не в отдельном `transcript_get`: разница между
    /// «покажи список» и «покажи одну целиком» здесь ровно в объёме текста, а не в действии, и
    /// второй инструмент с тем же самым доступом к тому же файлу заставлял бы агента выбирать
    /// между двумя способами сделать одно и то же (тот же довод, по которому `vocabulary_add`
    /// не имеет одиночного варианта).
    static let transcriptsListTool = MCPTool(
        name: "transcripts_list",
        description: "List transcripts of local files and links the user ran through Kekoso's " +
            "Transcribe section — newest first. Each entry is a summary: id, date, source, " +
            "duration, language and the opening characters of the text, because a single " +
            "transcript can run to hours of speech and a list of full texts would be truncated " +
            "before it reached you. Pass id to get exactly one transcript in full, with its " +
            "per-segment timestamps. Read-only: does not change or delete anything." +
            historyAccessNote,
        inputSchema: .object(properties: [
            "id": .primitive(
                "string",
                description: "Return this one transcript in full (text and segments) instead " +
                    "of a list of summaries. Ids come from a previous call without id."
            ),
            "limit": limitProperty,
            "since": sinceProperty,
            "until": untilProperty
        ]),
        outputSchema: listOutputSchema(key: "entries", item: .object(properties: [
            "id": .primitive("string"),
            "date": .primitive("string", description: "When it was transcribed, ISO 8601."),
            "source": .object(properties: [
                "kind": stringEnum(
                    ["file", "link"],
                    description: "Whether this transcript came from a local file or a link."
                ),
                "value": .primitive(
                    "string",
                    description: "The file path, or the link URL. The path is where the " +
                        "file was at the time — it may have moved or been deleted since."
                )
            ]),
            "duration": .primitive("number", description: "Length of the source media, in seconds."),
            "language": .primitive("string", description: "Language code of the transcript, when known."),
            "characterCount": .primitive("integer", description: "Length of the full text, in characters."),
            "preview": .primitive(
                "string",
                description: "Opening characters of the text. Present in list results; " +
                    "call again with id for the whole thing."
            ),
            "text": .primitive("string", description: "The full text. Present only when id was passed."),
            "segments": arraySchema(
                of: .object(properties: [
                    "text": .primitive("string"),
                    "startTime": .primitive("number", description: "Segment start, in seconds."),
                    "endTime": .primitive("number", description: "Segment end, in seconds.")
                ]),
                description: "Segments with timestamps. Present only when id was passed."
            )
        ])),
        annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, openWorldHint: false)
    )

    static let recordingsListTool = MCPTool(
        name: "recordings_list",
        description: "List the calls the user recorded with Kekoso — newest first — as " +
            "summaries: id, when it started, how long it ran, whether its transcript is ready, " +
            "and the opening lines. The full transcript of one call comes from recording_get; " +
            "a list of whole call transcripts would be truncated before it reached you. " +
            "Read-only: does not change or delete anything." + historyAccessNote,
        inputSchema: .object(properties: [
            "limit": limitProperty,
            "since": sinceProperty,
            "until": untilProperty
        ]),
        outputSchema: listOutputSchema(key: "recordings", item: .object(properties: [
            "id": .primitive("string", description: "Pass this to recording_get for the full transcript."),
            "startedAt": .primitive("string", description: "When the call started, ISO 8601."),
            "duration": .primitive("number", description: "How long the call ran, in seconds."),
            "state": .primitive(
                "string",
                description: "One of: recording, transcribing, ready, failed. Only \"ready\" " +
                    "means the transcript is complete; \"recording\" means the call is " +
                    "still being recorded right now."
            ),
            "failureReason": .primitive("string", description: "Why it failed. Present only when state is failed."),
            "progress": .primitive(
                "number",
                description: "Transcription progress, 0...1. Present only when state is transcribing."
            ),
            "language": .primitive("string", description: "Language code of the transcript, when known."),
            "lineCount": .primitive(
                "integer",
                description: "How many spoken turns the transcript holds. Zero is a legitimate " +
                    "outcome — nobody said anything — as well as the state before transcription finishes."
            ),
            "preview": .primitive("string", description: "Opening lines of the transcript, with speaker labels.")
        ])),
        annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, openWorldHint: false)
    )

    static let recordingGetTool = MCPTool(
        name: "recording_get",
        description: "Get the full transcript of one recorded call by its id, as a sequence of " +
            "spoken turns. Each turn says which side spoke: Kekoso records the microphone and " +
            "the system audio as two separate tracks, so \"who said what\" comes from the " +
            "recording itself rather than from guesswork. Read-only: does not change or delete " +
            "anything." + historyAccessNote,
        inputSchema: .object(
            properties: [
                "id": .primitive("string", description: "Recording id, as returned by recordings_list.")
            ],
            required: ["id"]
        ),
        outputSchema: .object(properties: [
            "id": .primitive("string"),
            "startedAt": .primitive("string", description: "When the call started, ISO 8601."),
            "duration": .primitive("number", description: "How long the call ran, in seconds."),
            "state": .primitive(
                "string",
                description: "One of: recording, transcribing, ready, failed. Anything other " +
                    "than \"ready\" means the transcript below is partial or absent."
            ),
            "language": .primitive("string", description: "Language code of the transcript, when known."),
            "text": .primitive(
                "string",
                description: "The whole transcript as plain text, one turn per line, each " +
                    "prefixed with the speaker."
            ),
            "lines": arraySchema(
                of: .object(properties: [
                    "track": stringEnum(
                        ["microphone", "system"],
                        description: "Which track this turn came from: microphone is the user " +
                            "themselves, system is everyone else on the call."
                    ),
                    "speaker": .primitive("string", description: "Human-readable label for the track."),
                    "text": .primitive("string"),
                    "startTime": .primitive("number", description: "Turn start, in seconds from the call start."),
                    "endTime": .primitive("number", description: "Turn end, in seconds from the call start.")
                ]),
                description: "Spoken turns in chronological order."
            )
        ]),
        annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, openWorldHint: false)
    )
}
