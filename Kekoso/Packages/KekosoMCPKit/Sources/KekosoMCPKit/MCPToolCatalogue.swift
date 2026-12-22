//
//  MCPToolCatalogue.swift
//  KekosoMCPKit
//

import Foundation

/// Единственный источник правды о том, какие инструменты MCP-контур отдаёт агенту (R9, R13).
///
/// Оба потребителя — хелпер `kekoso-mcp` (отвечает на `tools/list`) и приложение (исполняет
/// вызов) — читают этот же список, а не держат каждый свою копию: разъехавшиеся копии значили
/// бы, что агенту однажды предложат инструмент, которого исполнитель не знает, или наоборот.
///
/// Чистая функция без обращений к диску и без побочных эффектов — намеренно. Каталог описывает
/// *форму* инструментов, а не проверяет, что стоит на диске прямо сейчас (это дело исполнителя
/// вызова); единственный внешний факт, который каталогу нужен, — доступен ли путь через
/// YouTube-ссылку (AC12) — приходит параметром, а не читается из окружения самим каталогом.
public nonisolated enum MCPToolCatalogue {
    /// Каталог сокращается на один инструмент, если `youTubeAvailable == false` (AC12):
    /// `transcribe_url` не имеет смысла предлагать агенту, если скачивание по ссылке выключено
    /// (например, отсутствует соответствующая зависимость или функция отключена настройками),
    /// а не выглядеть рабочим и упасть при первом вызове.
    ///
    /// Четыре инструмента чтения истории (`history_list`, `transcripts_list`, `recordings_list`,
    /// `recording_get`) стоят в списке **всегда**, хотя их исполнение закрыто отдельным
    /// тумблером настроек (`AppPreferences.mcpHistoryAccess`, по умолчанию выключен). Прятать
    /// их из `tools/list` при выключенном тумблере было бы ровно той косметической защитой, из-за
    /// которой сломался `mcp-server-kubernetes` (CVE-2026-46519, см. doc-комментарий
    /// `MCPToolService`): список не защищает ничего, потому что вызвать инструмент можно и не
    /// заглядывая в него. Гейт стоит на исполнении — в `MCPHistoryTools`, — а описание каждого
    /// инструмента честно называет тумблер, чтобы отказ не выглядел для агента поломкой.
    public static func tools(youTubeAvailable: Bool) -> [MCPTool] {
        var result: [MCPTool] = [transcribeFileTool]
        if youTubeAvailable {
            result.append(transcribeURLTool)
        }
        result.append(contentsOf: [
            historyListTool,
            transcriptsListTool,
            recordingsListTool,
            recordingGetTool,
            vocabularyListTool,
            vocabularyAddTool,
            vocabularyRemoveTool,
            modelsListTool,
            modelInstallTool,
            modelRemoveTool
        ])
        result.append(contentsOf: profileTools)
        result.append(contentsOf: integrationTools)
        result.append(contentsOf: speakerTools)
        result.append(contentsOf: setupTools)
        return result
    }
}

// MARK: - Общие строительные блоки схем

/// Значения ниже используются в нескольких инструментах (`transcribe_file`, `transcribe_url`) —
/// заведены один раз, чтобы описание языка не разъехалось между ними.
///
/// Список кодов в схеме **не перечисляется**, хотя раньше перечислялся (`auto`, `ru`, `en`).
/// Пока `ASRLanguage` был перечислением из двух кейсов, полный список умещался в три строки; с
/// переходом на коды (`ASRLanguageCatalogue`, 99 языков) он умещаться перестал — а хуже того,
/// пакет `KekosoMCPKit` собирается отдельно от приложения и каталог языков не видит, так что
/// любой список здесь был бы копией, обречённой отстать от движка. Схема поэтому обещает не
/// конкретные коды, а форму: ISO 639-1. Неизвестный код приложение уже трактует как `auto`
/// (`LanguageCode.language(for:)`), то есть ошибка агента деградирует, а не ломает задачу.
/// Расширение внутримодульное, а не `private`: инструменты чтения истории живут отдельным файлом
/// (`MCPToolCatalogueHistory.swift` — вместе они перешагивают порог `file_length`), и
/// строительные блоки схем нужны им те же самые. Наружу пакета из каталога по-прежнему торчит
/// одна `tools(youTubeAvailable:)`.
extension MCPToolCatalogue {
    static let languageHintDescription =
        "Language hint for the ASR engine. Omit it (or pass \"auto\") to let the engine detect " +
        "the language itself; otherwise pass an ISO 639-1 code such as \"ru\", \"en\" or " +
        "\"de\". Naming a language can raise accuracy on single-language audio but suppresses " +
        "the other language in mixed speech. Codes the active model does not know are ignored " +
        "and treated as \"auto\"."

    /// Схема JSON-объекта с элементом-строкой из фиксированного набора значений.
    static func stringEnum(_ values: [String], description: String) -> MCPSchema {
        MCPSchema(.object([
            "type": "string",
            "description": .string(description),
            "enum": .array(values.map { .string($0) })
        ]))
    }

    /// Схема JSON-массива. `items` — уже готовая схема элемента, а не второй набор ключевых
    /// слов: массивы каталога всюду однородны (список сегментов, список записей словаря,
    /// список моделей), заводить под это отдельный тип поверх `MCPSchema.object` избыточно.
    static func arraySchema(of items: MCPSchema, description: String? = nil) -> MCPSchema {
        var fields: [String: MCPValue] = ["type": "array", "items": items.value]
        if let description {
            fields["description"] = .string(description)
        }
        return MCPSchema(.object(fields))
    }

    static var languageProperty: MCPSchema {
        MCPSchema(.object([
            "type": "string",
            "description": .string(languageHintDescription)
        ]))
    }

    /// Общий выход `transcribe_file`/`transcribe_url`: полный текст плюс разбор по сегментам
    /// с таймкодами — та же форма, что отдаёт `Transcript` (`Kekoso/ASR/ASREngine.swift`),
    /// так что каталог не обещает агенту данные, которых движок распознавания не производит.
    static var transcriptOutputSchema: MCPSchema {
        .object(properties: [
            "text": .primitive("string", description: "Full transcribed text."),
            "segments": arraySchema(
                of: .object(properties: [
                    "text": .primitive("string"),
                    "startTime": .primitive("number", description: "Segment start, in seconds."),
                    "endTime": .primitive("number", description: "Segment end, in seconds.")
                ]),
                description: "Per-token segments with timestamps, in case a caller needs " +
                    "alignment rather than only the full text."
            )
        ])
    }
}

// MARK: - transcribe_file, transcribe_url

private extension MCPToolCatalogue {
    static let transcribeFileTool = MCPTool(
        name: "transcribe_file",
        description: "Transcribe speech in a local audio or video file into text, using " +
            "Kekoso's on-device speech recognition. Runs entirely on this Mac: the audio, " +
            "the model, and the resulting text never leave the machine. Reads any file the " +
            "user's own account can open, without asking them first — so transcribe the file " +
            "the user actually named, and do not go looking through their disk on your own.",
        inputSchema: .object(
            properties: [
                "path": .primitive(
                    "string",
                    description: "Absolute path to the local audio or video file to " +
                        "transcribe (e.g. /Users/alex/Downloads/meeting.m4a). Relative " +
                        "paths are not supported."
                ),
                "language": languageProperty
            ],
            required: ["path"]
        ),
        outputSchema: transcriptOutputSchema,
        annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: false, openWorldHint: false)
    )

    /// `openWorldHint: true` — единственное место в каталоге, где это оправдано: скачивание
    /// звука по YouTube-ссылке — единственный сетевой вызов, который выполняет сам конвейер
    /// распознавания (см. doc-комментарий `## Key Patterns` в CLAUDE.md — «сеть живёт только
    /// в лицензиях, обновлениях и загрузке по YouTube-ссылке»); подпись честна об этом заранее,
    /// а не оставляет агента узнавать о сетевом обращении по факту.
    static let transcribeURLTool = MCPTool(
        name: "transcribe_url",
        description: "Download the audio track from a YouTube video URL and transcribe it " +
            "into text using Kekoso's on-device speech recognition. Fetching the video is " +
            "the only network access this operation performs; decoding and speech " +
            "recognition after that run locally on this Mac.",
        inputSchema: .object(
            properties: [
                "url": .primitive("string", description: "A YouTube video URL to download audio from."),
                "language": languageProperty
            ],
            required: ["url"]
        ),
        outputSchema: transcriptOutputSchema,
        annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: false, openWorldHint: true)
    )
}

// MARK: - vocabulary_list, vocabulary_add, vocabulary_remove

private extension MCPToolCatalogue {
    static let vocabularyListTool = MCPTool(
        name: "vocabulary_list",
        description: "List the user's custom vocabulary: word/phrase replacement rules " +
            "Kekoso applies to transcribed text after recognition (for example, correcting " +
            "names, jargon, or acronyms the ASR model tends to mis-hear). Read-only: does " +
            "not change anything.",
        inputSchema: .object(properties: [:]),
        outputSchema: .object(properties: [
            "entries": arraySchema(of: .object(properties: [
                "word": .primitive("string"),
                "replacement": .primitive(
                    "string",
                    description: "Empty means the entry only fixes the spelling/casing of " +
                        "word, without substituting it."
                )
            ]))
        ]),
        annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, openWorldHint: false)
    )

    /// Пакетный по умолчанию: одна запись — это список из одного правила, а не отдельная форма
    /// вызова. Отдельного «одиночного» варианта нет намеренно — две формы одного действия
    /// разошлись бы в поведении на краях (что считать успехом, если одно правило прошло,
    /// а второе нет), и агенту пришлось бы выбирать между ними без всякой пользы для человека.
    static let vocabularyAddTool = MCPTool(
        name: "vocabulary_add",
        description: "Add or update vocabulary rules (matched case-insensitively by word) " +
            "that Kekoso applies to transcribed text after recognition. Takes a batch: pass " +
            "every rule you want in one call — one rule is a list of one. Rules are applied " +
            "independently, and the result reports the outcome of each; a rule that could not " +
            "be applied does not stop the others. Matching is by exact word form, so " +
            "inflected forms need their own rules.",
        inputSchema: .object(
            properties: [
                "rules": arraySchema(
                    of: .object(
                        properties: [
                            "word": .primitive(
                                "string",
                                description: "The word or phrase to match in transcribed text (case-insensitive)."
                            ),
                            "replacement": .primitive(
                                "string",
                                description: "Text to substitute in place of word. Leave empty to only " +
                                    "fix the spelling/casing of word itself, without substituting it."
                            )
                        ],
                        required: ["word", "replacement"]
                    ),
                    description: "The rules to add or update. At least one."
                )
            ],
            required: ["rules"]
        ),
        outputSchema: .object(properties: [
            "results": arraySchema(of: .object(properties: [
                "word": .primitive("string"),
                "replacement": .primitive("string"),
                "outcome": .primitive(
                    "string",
                    description: "One of: added, updated, unchanged, skipped. \"skipped\" means the " +
                        "word had no usable text after normalization and no rule was stored."
                )
            ]))
        ]),
        annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: false, openWorldHint: false)
    )

    /// `requiresUserInteraction: true` — то, что закрывает R18 механически для этого
    /// инструмента: удаление правила требует подтверждения человека в окне Kekoso и не
    /// возвращается выполненным немедленно, а не тихо стирает запись пользователя по слову
    /// агента.
    static let vocabularyRemoveTool = MCPTool(
        name: "vocabulary_remove",
        description: "Remove vocabulary rules by their words (case-insensitive match). " +
            "Takes a batch: pass every word you want gone in one call — one word is a list " +
            "of one — and the whole batch is confirmed by the user together, in a single " +
            "request. Destructive: this requires the user to confirm the removal in Kekoso's " +
            "window and does NOT complete immediately — the initial call returns a pending " +
            "confirmation request, not the completed removal. There is no separate tool or " +
            "id argument to poll that request: call vocabulary_remove again with the same " +
            "words to check on it. A repeat call for the same set of words never creates a " +
            "second request — while the user has not yet responded it returns the same " +
            "pending request again, and once they have (or the request has expired " +
            "unanswered) it returns that outcome instead. A different set of words is a " +
            "different request, so do not re-send the batch with one word added or dropped " +
            "while you are waiting on it.",
        inputSchema: .object(
            properties: [
                "words": arraySchema(
                    of: .primitive("string"),
                    description: "Words of the rules to remove. At least one."
                )
            ],
            required: ["words"]
        ),
        outputSchema: .object(properties: [
            "removed": arraySchema(
                of: .primitive("string"),
                description: "Words the user confirmed removing. A rule that was not in the " +
                    "vocabulary is not an error — it simply does not appear here."
            )
        ]),
        annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: true, openWorldHint: false),
        requiresUserInteraction: true
    )
}

// MARK: - models_list, model_install, model_remove

private extension MCPToolCatalogue {
    static let modelsListTool = MCPTool(
        name: "models_list",
        description: "List the speech recognition models Kekoso knows about, each marked " +
            "with whether it is currently installed on this Mac. Read-only: does not " +
            "install, remove, or change anything.",
        inputSchema: .object(properties: [:]),
        outputSchema: .object(properties: [
            "models": arraySchema(of: .object(properties: [
                "identifier": .primitive("string"),
                "displayName": .primitive("string"),
                "installed": .primitive("boolean")
            ]))
        ]),
        annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, openWorldHint: false)
    )

    /// `openWorldHint: true`: installing a model downloads its weights from the model's
    /// remote repository — the only network access this operation performs.
    static let modelInstallTool = MCPTool(
        name: "model_install",
        description: "Install a speech recognition model by its identifier, downloading its " +
            "weights onto this Mac. Fetching the weights is the only network access this " +
            "operation performs; recognition itself always runs locally once a model is installed.",
        inputSchema: .object(
            properties: [
                "identifier": .primitive("string", description: "Model identifier, as returned by models_list.")
            ],
            required: ["identifier"]
        ),
        outputSchema: .object(properties: [
            "installed": .primitive("boolean", description: "Whether the model is installed after this call.")
        ]),
        annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: false, openWorldHint: true)
    )

    /// `requiresUserInteraction: true` — same reasoning as `vocabulary_remove`: freeing disk
    /// space by deleting model weights is irreversible without a fresh download, so the human
    /// confirms it in Kekoso's window first.
    static let modelRemoveTool = MCPTool(
        name: "model_remove",
        description: "Remove an installed speech recognition model from disk, freeing the " +
            "space it used. Destructive: this requires the user to confirm the removal in " +
            "Kekoso's window and does NOT complete immediately — the initial call returns a " +
            "pending confirmation request, not the completed removal. There is no separate " +
            "tool or id argument to poll that request: call model_remove again with the same " +
            "identifier to check on it. A repeat call for the same identifier never creates a " +
            "second request — while the user has not yet responded it returns the same " +
            "pending request again, and once they have (or the request has expired " +
            "unanswered) it returns that outcome instead.",
        inputSchema: .object(
            properties: [
                "identifier": .primitive("string", description: "Model identifier, as returned by models_list.")
            ],
            required: ["identifier"]
        ),
        outputSchema: .object(properties: [
            "removed": .primitive("boolean", description: "Whether the model was installed and got removed.")
        ]),
        annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: true, openWorldHint: false),
        requiresUserInteraction: true
    )
}
