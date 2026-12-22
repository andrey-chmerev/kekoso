//
//  MCPHistoryLogicTests.swift
//  KekosoTests
//

import Foundation
import KekosoMCPKit
import Testing
@testable import Kekoso

/// Решения четырёх инструментов чтения истории: разбор аргументов агента, окно выборки,
/// превью и обрезка длинного ответа. Всё — без диска и без сокета, ровно ради чего логика
/// и вынесена из `MCPHistoryTools`.
@Suite("Чтение истории через MCP — решения (MCPHistoryLogic)")
struct MCPHistoryLogicTests {
    private func date(_ iso: String) throws -> Date {
        try #require(MCPHistoryLogic.date(from: iso, timeZone: TimeZone(identifier: "UTC") ?? .current))
    }

    // MARK: - limit

    @Test("отсутствующий limit — значение по умолчанию, а не ошибка")
    func missingLimitFallsBackToDefault() throws {
        #expect(try MCPHistoryLogic.limit(from: nil).get() == MCPHistoryLogic.defaultLimit)
        #expect(try MCPHistoryLogic.limit(from: .null).get() == MCPHistoryLogic.defaultLimit)
    }

    @Test("limit больше потолка обрезается до потолка, а не отклоняется")
    func oversizedLimitIsClamped() throws {
        #expect(try MCPHistoryLogic.limit(from: .int(100_000)).get() == MCPHistoryLogic.maxLimit)
    }

    @Test("ноль, отрицательное и не-число — ошибки: агент обязан узнать, что ошибся")
    func invalidLimitIsRejected() {
        for value: MCPValue in [.int(0), .int(-5), .string("50"), .bool(true)] {
            switch MCPHistoryLogic.limit(from: value) {
            case .success(let limit):
                Issue.record("\(value) не должно приниматься, а вернуло \(limit)")
            case .failure(let error):
                #expect(!error.message.isEmpty)
            }
        }
    }

    // MARK: - since/until

    @Test("полный ISO 8601 и голая дата читаются оба")
    func bothDateFormsAreParsed() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let stamped = try #require(MCPHistoryLogic.date(from: "2026-08-30T14:05:00Z", timeZone: utc))
        let plain = try #require(MCPHistoryLogic.date(from: "2026-08-30", timeZone: utc))

        // Голая дата — полночь, то есть на 14:05 раньше отметки того же дня.
        #expect(stamped.timeIntervalSince(plain) == 14 * 3600 + 5 * 60)
    }

    @Test("голая дата — местная полночь, а не UTC")
    func plainDateIsLocalMidnight() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let inUTC = try #require(MCPHistoryLogic.date(from: "2026-08-30", timeZone: utc))
        let inBerlin = try #require(MCPHistoryLogic.date(from: "2026-08-30", timeZone: berlin))

        // Берлинская полночь наступает раньше UTC-полуночи — на смещение пояса (летом 2 часа).
        #expect(inUTC.timeIntervalSince(inBerlin) == 2 * 3600)
    }

    @Test("мусор вместо даты — ошибка с примером верного формата")
    func unparsableDateIsRejected() {
        switch MCPHistoryLogic.window(since: .string("вчера"), until: nil) {
        case .success(let window):
            Issue.record("«вчера» не должно разбираться в дату, а вернуло \(String(describing: window))")
        case .failure(let error):
            #expect(error.message.contains("ISO 8601"))
            #expect(error.message.contains("since"))
        }
    }

    @Test("перевёрнутое окно отклоняется, а не отдаёт пустой список")
    func swappedWindowIsRejected() {
        switch MCPHistoryLogic.window(since: .string("2026-08-30"), until: .string("2026-08-01")) {
        case .success:
            Issue.record("since позже until обязано быть ошибкой: пустой ответ агент прочитает как «записей нет»")
        case .failure(let error):
            #expect(error.message.contains("since"))
        }
    }

    @Test("обе границы включающие: запрос на один день находит запись этого дня")
    func windowBoundsAreInclusive() throws {
        let window = MCPHistoryLogic.Window(
            since: try date("2026-08-30T00:00:00Z"),
            until: try date("2026-08-30T23:59:59Z")
        )
        #expect(MCPHistoryLogic.matches(try date("2026-08-30T00:00:00Z"), window: window))
        #expect(MCPHistoryLogic.matches(try date("2026-08-30T23:59:59Z"), window: window))
        #expect(!MCPHistoryLogic.matches(try date("2026-08-29T23:59:59Z"), window: window))
        #expect(!MCPHistoryLogic.matches(try date("2026-08-31T00:00:00Z"), window: window))
    }

    // MARK: - Отбор

    @Test("отбор отдаёт свежие первыми, режет по limit и сообщает полное число подошедших")
    func selectionIsNewestFirstAndReportsTotal() throws {
        let dates = try [
            date("2026-08-28T10:00:00Z"),
            date("2026-08-30T10:00:00Z"),
            date("2026-08-29T10:00:00Z")
        ]
        let picked = MCPHistoryLogic.select(dates, date: { $0 }, window: .unbounded, limit: 2)

        #expect(picked.entries == [try date("2026-08-30T10:00:00Z"), try date("2026-08-29T10:00:00Z")])
        #expect(picked.totalCount == 3, "агент обязан видеть, что перед ним срез, а не вся история")
    }

    @Test("общее число считается по окну, а не по всему хранилищу")
    func totalCountRespectsTheWindow() throws {
        let dates = try [
            date("2026-07-01T10:00:00Z"),
            date("2026-08-30T10:00:00Z"),
            date("2026-08-29T10:00:00Z")
        ]
        let window = MCPHistoryLogic.Window(since: try date("2026-08-01T00:00:00Z"), until: nil)
        let picked = MCPHistoryLogic.select(dates, date: { $0 }, window: window, limit: 1)

        #expect(picked.entries.count == 1)
        #expect(picked.totalCount == 2)
    }

    // MARK: - Превью и обрезка

    @Test("короткий текст проходит превью без многоточия")
    func shortTextIsNotTruncated() {
        #expect(MCPHistoryLogic.preview("  Привет  ") == "Привет")
    }

    @Test("длинный текст режется по символам и получает многоточие")
    func longTextGetsEllipsis() {
        let preview = MCPHistoryLogic.preview(String(repeating: "а", count: 400))
        #expect(preview.count == MCPHistoryLogic.previewLength + 1)
        #expect(preview.hasSuffix("…"))
    }

    @Test("превью не разваливает составной эмодзи пополам")
    func previewCutsOnGraphemeBoundaries() {
        let flag = "🇷🇺"
        let text = String(repeating: flag, count: 200)
        let preview = MCPHistoryLogic.preview(text, limit: 3)
        #expect(preview == flag + flag + flag + "…")
    }

    @Test("ответ короче потолка не трогается вовсе")
    func shortAnswerIsUntouched() {
        let shaped = MCPHistoryLogic.shape(text: "короткий ответ", hint: "подсказка")
        #expect(shaped.text == "короткий ответ")
        #expect(!shaped.truncated)
    }

    @Test("ответ длиннее потолка режется с честным маркером и подсказкой, что делать дальше")
    func longAnswerIsTruncatedWithHint() {
        let text = String(repeating: "a", count: MCPOutputLimit.maxCharacters + 10)
        let shaped = MCPHistoryLogic.shape(text: text, hint: "Lower limit.")

        #expect(shaped.truncated)
        #expect(shaped.text.contains("TRUNCATED"))
        #expect(shaped.text.contains("Lower limit."))
        // Маркер обещает ровно то, что есть: путь к файлу с полным текстом (как у
        // `MCPOutputLimit.shape`) здесь не обещается — файла с готовым ответом не существует.
        #expect(!shaped.text.contains("saved at"))
    }

    // MARK: - Машиночитаемые имена

    @Test("исход доставки — имя кейса и причина, а не локализованная подпись раздела")
    func outcomeNamesAreStable() {
        #expect(MCPHistoryLogic.outcome(.delivered).name == "delivered")
        #expect(MCPHistoryLogic.outcome(.pending).name == "pending")

        let failed = MCPHistoryLogic.outcome(.notDelivered(reason: "no input field"))
        #expect(failed.name == "notDelivered")
        #expect(failed.failureReason == "no input field")

        // Подпись раздела локализуется вместе с интерфейсом, и агент не должен зависеть от неё.
        #expect(MCPHistoryLogic.outcome(.delivered).name != HistoryLogic.outcomeLabel(.delivered))
    }

    @Test("состояние записи созвона несёт долю выполнения и причину отказа только своим кейсам")
    func recordingStateNamesCarryTheirPayload() {
        #expect(MCPHistoryLogic.state(.recording).name == "recording")
        #expect(MCPHistoryLogic.state(.ready).progress == nil)

        let transcribing = MCPHistoryLogic.state(.transcribing(0.4))
        #expect(transcribing.name == "transcribing")
        #expect(transcribing.progress == 0.4)

        let failed = MCPHistoryLogic.state(.failed("disk full"))
        #expect(failed.name == "failed")
        #expect(failed.failureReason == "disk full")
    }

    @Test("источник расшифровки разводится на файл и ссылку")
    func sourceKindsAreDistinguished() {
        #expect(MCPHistoryLogic.source(.file(path: "/tmp/a.m4a")) == ("file", "/tmp/a.m4a"))
        #expect(MCPHistoryLogic.source(.link(url: "https://y.tube/x")) == ("link", "https://y.tube/x"))
    }
}
