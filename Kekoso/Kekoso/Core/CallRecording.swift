//
//  CallRecording.swift
//  Kekoso
//

import Foundation

/// Дорожка записи созвона: чей это звук.
///
/// Две дорожки, а не одна смикшированная, — осознанный выбор (research.md `call-recording`,
/// Decision Log «Две дорожки, а не один смикшированный файл»): на смеси двух голосов
/// распознавание заметно хуже, а раздельные дорожки бесплатно дают то, ради чего обычно ставят
/// диаризацию, — видно, кто говорил.
nonisolated enum RecordingTrack: String, Codable, CaseIterable, Sendable {
    /// Микрофон — то, что говорил сам человек.
    case microphone

    /// Системный звук — то, что звучало из динамиков: собеседники.
    case system

    /// Как называть говорящего в стенограмме.
    ///
    /// Живёт здесь, а не в слое экрана, потому что это не только подпись в интерфейсе: та же
    /// метка уезжает в экспортируемые txt/srt/vtt, то есть является частью формата выгрузки.
    /// Держать её в двух местах значило бы однажды выгрузить файл с одними названиями сторон,
    /// а показать на экране другие.
    var speakerLabel: String {
        switch self {
        case .microphone: return Localized.text("You")
        case .system: return Localized.text("Others")
        }
    }
}

/// Одна реплика в ленте стенограммы созвона — с указанием стороны и таймкодами.
///
/// Отдельный тип от `FileTranscriptSegment` намеренно: тот описывает сегмент расшифровки
/// **одного** источника и стороны разговора не знает вовсе. Здесь сторона — обязательное поле,
/// без которого лента созвона теряет весь смысл.
nonisolated struct CallTranscriptLine: Codable, Equatable, Sendable {
    /// С какой дорожки пришла реплика — это и есть ответ на вопрос «кто говорил».
    let track: RecordingTrack
    let text: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    var speaker: Int?
    var speakerName: String?
    var voiceID: UUID?

    var speakerLabel: String {
        speakerName ?? speaker.map(SpeakerLogic.label) ?? track.speakerLabel
    }
}

/// Состояние записи созвона.
///
/// Разные случаи разведены кейсами, а не парой «флаг + опциональный текст» (тот же приём, что
/// `JobState` у очереди файлов): `.transcribing` несёт долю выполнения, `.failed` — причину, и
/// ни одно из этих значений не имеет смысла в остальных состояниях.
nonisolated enum CallRecordingState: Codable, Equatable, Sendable {
    /// Запись идёт прямо сейчас.
    case recording

    /// Идёт распознавание. `Double` — доля выполнения, 0...1, усреднённая по обеим дорожкам.
    case transcribing(Double)

    /// Стенограмма готова.
    case ready

    /// Запись или распознавание провалились; строка — причина для человека.
    case failed(String)

    /// Занята ли запись работой прямо сейчас.
    ///
    /// Отдельным свойством, а не разбором состояния на месте вызова: вопрос «идёт ли работа»
    /// задают и экран (показать прогресс), и чистка по сроку хранения (не трогать живую
    /// запись), и удаление (запретить). Три места, разбирающие кейсы самостоятельно, однажды
    /// разошлись бы в ответе.
    var isInProgress: Bool {
        switch self {
        case .recording, .transcribing: return true
        case .ready, .failed: return false
        }
    }

    // MARK: - Codable

    /// Форма на диске: `{"kind": "...", "progress": 0.5}` / `{"kind": "failed", "reason": "..."}`.
    ///
    /// Кодирование написано руками, а не синтезировано, ради одного свойства: **незнакомый
    /// `kind` не должен ронять декодирование**. Синтезированный `Codable` для enum с
    /// ассоциированными значениями на неизвестном ключе бросает — и запись, сделанная будущей
    /// версией приложения, сделала бы нечитаемой не только себя (это ещё полбеды), но и весь
    /// обход папки записей, если бы тот падал на первой же такой. Правило то же, что в
    /// `ShortcutBindings.init(from:)`: место отказа — один элемент, а не весь набор.
    private enum CodingKeys: String, CodingKey {
        case kind, progress, reason
    }

    private enum Kind: String {
        case recording, transcribing, ready, failed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKind = try container.decode(String.self, forKey: .kind)
        switch Kind(rawValue: rawKind) {
        case .recording:
            self = .recording
        case .transcribing:
            self = .transcribing(try container.decodeIfPresent(Double.self, forKey: .progress) ?? 0)
        case .ready:
            self = .ready
        case .failed:
            self = .failed(try container.decodeIfPresent(String.self, forKey: .reason) ?? "")
        case nil:
            // Состояние из версии, которой ещё не было, когда писался этот код. Запись
            // существует и читается — но что с ней делать, мы не знаем, и притворяться готовой
            // (`.ready`, то есть «вот твоя стенограмма») было бы ложью. `.failed` — честный
            // ответ: показать запись, объяснить, что состояние незнакомое.
            self = .failed(Localized.text("""
                Unknown state “\(rawKind)” — this recording was made by a newer version of Kekoso.
                """))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .recording:
            try container.encode(Kind.recording.rawValue, forKey: .kind)
        case .transcribing(let progress):
            try container.encode(Kind.transcribing.rawValue, forKey: .kind)
            try container.encode(progress, forKey: .progress)
        case .ready:
            try container.encode(Kind.ready.rawValue, forKey: .kind)
        case .failed(let reason):
            try container.encode(Kind.failed.rawValue, forKey: .kind)
            try container.encode(reason, forKey: .reason)
        }
    }
}

/// Одна запись созвона: что записали и что из этого получилось.
///
/// `nonisolated` value-тип: им оперируют и хранилище на диске (`RecordingStore`), и координатор,
/// и экран — при дефолтной `MainActor`-изоляции проекта без явного `nonisolated` каждое
/// обращение с фоновой очереди формально пересекало бы границу актора.
nonisolated struct CallRecording: Codable, Equatable, Identifiable, Sendable {
    /// `var` с начальным значением, а не `let`: так синтезированный `Codable` может присвоить
    /// прочитанный с диска идентификатор (у `let` с готовым значением он бы его молча
    /// проигнорировал), а вызывающий код получает свободный конструктор без указания id для
    /// новой записи.
    var id = UUID()

    /// Когда запись началась — по этому полю запись сортируется в разделе и чистится по сроку
    /// хранения.
    let startedAt: Date

    /// Длительность в секундах. `var`: пока запись идёт, она растёт, и окончательное значение
    /// известно только на остановке.
    var duration: TimeInterval

    var state: CallRecordingState

    /// Склеенная лента реплик обеих сторон. Пуста, пока распознавание не закончилось, и может
    /// остаться пустой законно — если весь созвон промолчали.
    var lines: [CallTranscriptLine] = []

    /// Код языка расшифровки ("ru", "en"). Строка, а не `ASRLanguage`, — по той же причине, что
    /// в `FileTranscriptRecord`: формат хранения на диске не должен зависеть от типа, чья форма
    /// принадлежит ASR-слою.
    var language: String?
}
