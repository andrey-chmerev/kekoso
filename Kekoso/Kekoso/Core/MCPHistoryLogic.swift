//
//  MCPHistoryLogic.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Решения четырёх инструментов чтения истории (`history_list`, `transcripts_list`,
/// `recordings_list`, `recording_get`), вынесенные из грязного `MCPHistoryTools` — тем же
/// приёмом и по той же причине, что `DictationLogic` рядом с `DictationCoordinator`: разбор
/// аргументов агента, окно выборки и обрезка превью обязаны проверяться тестом без единого
/// файла на диске и без живого сокета.
///
/// Три хранилища истории (диктовка, расшифровки файлов, записи созвонов) хранят записи в трёх
/// разных типах, и общего протокола «запись истории» у них нет и не заводится: у них по-разному
/// называется даже дата (`date` против `startedAt`). Поэтому отбор здесь — обобщённый
/// `select(_:date:window:limit:)` с извлечением даты замыканием, а не три почти одинаковые
/// функции, которые однажды разъедутся в трактовке границ окна.
nonisolated enum MCPHistoryLogic {
    /// Сколько записей отдаётся, если агент не попросил иного. Полсотни — компромисс: столько
    /// диктовок укладывается в ответ целиком, и этого хватает, чтобы увидеть повторяющуюся
    /// ошибку распознавания, ради которой историю обычно и читают.
    static let defaultLimit = 50

    /// Потолок `limit`. Существует не ради экономии на нашей стороне, а ради самого агента:
    /// ответ длиннее клиентского лимита он получит обрезанным (см. `MCPOutputLimit`), и лучше
    /// честно отдать 500 записей и сказать, сколько всего подошло, чем молча отдать хвост
    /// неизвестной длины.
    static let maxLimit = 500

    /// Длина превью в символах. Первые пара предложений отвечают на вопрос «эта ли запись
    /// мне нужна», а больше от превью и не требуется — полный текст берётся отдельным вызовом.
    static let previewLength = 280

    /// Окно выборки по времени. Обе границы включающие: агент, попросивший `since: "2026-08-30"`
    /// и `until: "2026-08-30"`, ждёт записи за это число, а не пустой ответ.
    struct Window: Equatable {
        var since: Date?
        var until: Date?

        static let unbounded = Window(since: nil, until: nil)
    }

    /// Ошибка разбора аргументов — текстом для агента, а не кодом: он читает её сам и
    /// исправляется (см. doc-комментарий `MCPToolError`).
    struct ArgumentError: Equatable, Error {
        let message: String
    }

    // MARK: - Разбор аргументов

    /// Разбирает `limit`. Отсутствие — не ошибка (значение по умолчанию), а вот ноль,
    /// отрицательное число или строка вместо числа — ошибка: все три означают, что агент
    /// ошибся, и молча подставить умолчание значило бы скрыть от него эту ошибку.
    static func limit(from value: MCPValue?) -> Result<Int, ArgumentError> {
        guard let value, value != .null else { return .success(defaultLimit) }
        guard let number = value.int else {
            return .failure(ArgumentError(message: "\"limit\" must be an integer number of entries."))
        }
        guard number > 0 else {
            return .failure(ArgumentError(message: "\"limit\" must be greater than zero."))
        }
        return .success(min(number, maxLimit))
    }

    /// Разбирает пару `since`/`until` в окно.
    ///
    /// Перевёрнутое окно (`since` позже `until`) отклоняется, а не отдаёт пустой список: пустой
    /// ответ агент прочитает как «записей нет» и сделает вывод об истории пользователя, тогда
    /// как на самом деле он перепутал границы местами.
    static func window(
        since: MCPValue?,
        until: MCPValue?,
        timeZone: TimeZone = .current
    ) -> Result<Window, ArgumentError> {
        let parsedSince: Date?
        switch boundary(since, name: "since", timeZone: timeZone) {
        case .success(let date): parsedSince = date
        case .failure(let error): return .failure(error)
        }

        let parsedUntil: Date?
        switch boundary(until, name: "until", timeZone: timeZone) {
        case .success(let date): parsedUntil = date
        case .failure(let error): return .failure(error)
        }

        if let parsedSince, let parsedUntil, parsedSince > parsedUntil {
            return .failure(ArgumentError(
                message: "\"since\" is later than \"until\" — the window is empty. Did you swap them?"
            ))
        }
        return .success(Window(since: parsedSince, until: parsedUntil))
    }

    private static func boundary(
        _ value: MCPValue?,
        name: String,
        timeZone: TimeZone
    ) -> Result<Date?, ArgumentError> {
        guard let value, value != .null else { return .success(nil) }
        guard let text = value.string else {
            return .failure(ArgumentError(message: "\"\(name)\" must be an ISO 8601 string."))
        }
        guard let date = date(from: text, timeZone: timeZone) else {
            return .failure(ArgumentError(
                message: "Could not read \"\(name)\" as a date: \"\(text)\". Use ISO 8601 — " +
                    "\"2026-08-30T14:05:00Z\" or \"2026-08-30\"."
            ))
        }
        return .success(date)
    }

    /// Разбирает момент времени из строки агента: полный ISO 8601 либо голая дата.
    ///
    /// Голая дата читается как **местная** полночь, а не UTC: человек, попросивший «что я
    /// диктовал 30 августа», имеет в виду своё 30 августа, а не сдвинутое на часовой пояс.
    static func date(from text: String, timeZone: TimeZone = .current) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        let internet = ISO8601DateFormatter()
        internet.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = internet.date(from: trimmed) { return date }

        internet.formatOptions = [.withInternetDateTime]
        if let date = internet.date(from: trimmed) { return date }

        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = timeZone
        plain.dateFormat = "yyyy-MM-dd"
        return plain.date(from: trimmed)
    }

    /// Момент времени в ответе — всегда полный ISO 8601 в UTC. Один формат на все четыре
    /// инструмента: агенту, разобравшему дату в одном ответе, не приходится гадать про второй.
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    // MARK: - Отбор записей

    /// Подходит ли запись под окно. Границы включающие — см. `Window`.
    static func matches(_ date: Date, window: Window) -> Bool {
        if let since = window.since, date < since { return false }
        if let until = window.until, date > until { return false }
        return true
    }

    /// Отбирает записи под окно, сортирует свежими вперёд и режет по `limit`.
    ///
    /// Возвращает и общее число подошедших записей: без него агент не отличит «это вся история»
    /// от «это первые 50 из 900» и будет делать выводы по срезу, считая его полным.
    static func select<Element>(
        _ items: [Element],
        date: (Element) -> Date,
        window: Window,
        limit: Int
    ) -> (entries: [Element], totalCount: Int) {
        let matching = items
            .filter { matches(date($0), window: window) }
            .sorted { date($0) > date($1) }
        return (Array(matching.prefix(limit)), matching.count)
    }

    // MARK: - Форма ответа

    /// Первые символы текста — с многоточием, если что-то отрезано.
    ///
    /// Режет по символам (графемным кластерам), а не по байтам или скалярам, — тем же правилом,
    /// что `MCPOutputLimit.shape`: составной эмодзи не должен разваливаться пополам.
    static func preview(_ text: String, limit: Int = previewLength) -> String {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > limit else { return normalized }
        return String(normalized.prefix(limit)) + "…"
    }

    /// Обрезает ответ, если он длиннее того, что клиент готов принять, — и говорит об этом
    /// прямо в тексте.
    ///
    /// Потолок берётся у `MCPOutputLimit.maxCharacters`, а не заводится второй: это одна и та
    /// же граница клиента, и разъехавшиеся числа означали бы, что один инструмент режет там,
    /// где второй ещё нет. Сам `MCPOutputLimit.shape` здесь не годится: его маркер обещает
    /// агенту путь к файлу с полным текстом (`transcribe_file` действительно пишет такой файл
    /// до ответа), а у чтения истории файла с готовым ответом нет — вместо ложного обещания
    /// маркер несёт `hint`: что сделать, чтобы получить остальное.
    static func shape(text: String, hint: String) -> (text: String, truncated: Bool) {
        let totalLength = text.count
        guard totalLength > MCPOutputLimit.maxCharacters else { return (text, false) }
        let head = String(text.prefix(MCPOutputLimit.maxCharacters))
        let notice = "\n\n[TRUNCATED: showing first \(MCPOutputLimit.maxCharacters) of " +
            "\(totalLength) characters.] \(hint)"
        return (head + notice, true)
    }

    /// Исход доставки диктовки в машиночитаемом виде плюс причина неудачи, если она была.
    ///
    /// Имена кейсов, а не человеческие подписи `HistoryLogic.outcomeLabel`: те локализованы и
    /// меняются вместе с интерфейсом, а агент сравнивает строку с константой, и перевод раздела
    /// на другой язык не должен ломать его логику.
    static func outcome(_ outcome: TranscriptDeliveryOutcome) -> (name: String, failureReason: String?) {
        switch outcome {
        case .delivered: return ("delivered", nil)
        case .pending: return ("pending", nil)
        case .notDelivered(let reason): return ("notDelivered", reason)
        }
    }

    /// Состояние записи созвона в ответе агенту: имя кейса плюс то, что несёт только этот кейс.
    ///
    /// Отдельный тип, а не кортеж из трёх членов: доля выполнения есть только у
    /// `.transcribing`, причина — только у `.failed` (см. doc-комментарий `CallRecordingState`),
    /// и у полей должны быть имена, а не позиции.
    struct RecordingStateDescription: Equatable {
        let name: String
        var progress: Double?
        var failureReason: String?
    }

    /// Состояние записи созвона в машиночитаемом виде — по той же причине, что и `outcome`:
    /// подписи раздела локализуются, а агент сравнивает строку с константой.
    static func state(_ state: CallRecordingState) -> RecordingStateDescription {
        switch state {
        case .recording:
            return RecordingStateDescription(name: "recording")
        case .transcribing(let progress):
            return RecordingStateDescription(name: "transcribing", progress: progress)
        case .ready:
            return RecordingStateDescription(name: "ready")
        case .failed(let reason):
            return RecordingStateDescription(name: "failed", failureReason: reason)
        }
    }

    /// Источник расшифровки файла или ссылки — вид и значение.
    static func source(_ source: FileTranscriptSource) -> (kind: String, value: String) {
        switch source {
        case .file(let path): return ("file", path)
        case .link(let url): return ("link", url)
        }
    }
}
