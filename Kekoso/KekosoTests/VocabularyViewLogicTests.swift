//
//  VocabularyViewLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

// MARK: - Помощники

/// Файл на диске — только путь и расширение, содержимое разбору здесь не нужно: раздел
/// решает судьбу файла до его чтения.
private func file(_ name: String) -> URL {
    URL(fileURLWithPath: "/Users/someone/Downloads/\(name)")
}

/// Запись словаря в том виде, в каком её вернуло бы хранилище.
private func entry(_ word: String, _ replacement: String = "") -> VocabularyEntry {
    VocabularyEntry(word: word, replacement: replacement, source: .manual)
}

/// Есть ли в строке кириллица — интерфейс приложения английский (конвенция проекта, R15).
private func containsCyrillic(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.value >= 0x0400 && $0.value <= 0x04FF }
}

// MARK: - Отправка поля ввода

@Suite("Отправка поля ввода словаря")
struct VocabularyViewLogicSubmitTests {
    @Test("⏎ на непустом вводе добавляет термин")
    func returnAddsTerm() {
        let intent = VocabularyViewLogic.submitIntent(for: "OpenAI", isCommandPressed: false)

        #expect(intent == .addTerm("OpenAI"))
    }

    @Test("⏎ отдаёт искомое уже нормализованным")
    func returnNormalizesWord() {
        let intent = VocabularyViewLogic.submitIntent(for: "  speech   to to\u{00A0}text ", isCommandPressed: false)

        #expect(intent == .addTerm("speech to to text"))
    }

    @Test("⌘⏎ переводит к вводу замены, а не добавляет термин")
    func commandReturnEditsReplacement() {
        let intent = VocabularyViewLogic.submitIntent(for: "OpenAI", isCommandPressed: true)

        #expect(intent == .editReplacement("OpenAI"))
    }

    @Test("⏎ на пустом вводе не делает ничего")
    func returnOnEmptyIgnores() {
        #expect(VocabularyViewLogic.submitIntent(for: "", isCommandPressed: false) == .ignore)
    }

    @Test("⏎ на одних пробелах не делает ничего")
    func returnOnBlankIgnores() {
        #expect(VocabularyViewLogic.submitIntent(for: "   \u{00A0}\t ", isCommandPressed: false) == .ignore)
    }

    @Test("⌘⏎ на пустом вводе тоже не делает ничего")
    func commandReturnOnEmptyIgnores() {
        #expect(VocabularyViewLogic.submitIntent(for: "  ", isCommandPressed: true) == .ignore)
    }
}

// MARK: - Ручное добавление

@Suite("Ручное добавление записи словаря")
struct VocabularyViewLogicManualEntryTests {
    @Test("Новое слово добавляется")
    func newWordIsAdded() throws {
        let outcome = VocabularyViewLogic.addEntry(word: "OpenAI", to: [])

        #expect(outcome.change == .added)
        #expect(outcome.entries.count == 1)
        let saved = try #require(outcome.entries.first)
        #expect(saved.word == "OpenAI")
        #expect(saved.source == .manual)
        #expect(outcome.message.contains("added"))
    }

    @Test("Существующее искомое в другом регистре обновляет запись, а не добавляет вторую")
    func existingWordInAnotherCaseIsUpdated() throws {
        let outcome = VocabularyViewLogic.addEntry(
            word: "openai",
            replacement: "OpenAI",
            to: [entry("OpenAI")]
        )

        #expect(outcome.change == .updated)
        #expect(outcome.message.contains("updated"))
        #expect(!outcome.message.contains("added"))
        #expect(outcome.entries.count == 1)
        let saved = try #require(outcome.entries.first)
        #expect(saved.replacement == "OpenAI")
    }

    @Test("Повтор того же самого ничего не меняет и говорит об этом")
    func repeatedEntryIsUnchanged() {
        let outcome = VocabularyViewLogic.addEntry(word: "OpenAI", to: [entry("OpenAI")])

        #expect(outcome.change == .unchanged)
        #expect(outcome.entries.count == 1)
        #expect(!outcome.message.isEmpty)
    }

    @Test("Ввод из одних пробелов отклоняется с непустой причиной")
    func blankWordIsRejected() {
        let existing = [entry("OpenAI")]
        let outcome = VocabularyViewLogic.addEntry(word: " \u{00A0} ", to: existing)

        #expect(outcome.change == .rejected)
        #expect(!outcome.message.isEmpty)
        #expect(outcome.entries == existing)
    }

    @Test("Сообщение об исходе — английское")
    func outcomeMessageIsEnglish() {
        let outcome = VocabularyViewLogic.addEntry(word: "kekoso", replacement: "Kekoso", to: [])

        #expect(!containsCyrillic(outcome.message))
    }
}

// MARK: - Перетаскивание файлов

@Suite("Перетаскивание файлов в словарь")
struct VocabularyViewLogicDropTests {
    @Test("Файл .csv принимается без отказа")
    func csvIsAccepted() {
        let outcome = VocabularyViewLogic.evaluateDrop([file("terms.csv")])

        #expect(outcome.accepted == file("terms.csv"))
        #expect(outcome.rejectionMessage == nil)
    }

    @Test("Файл .txt принимается — расширение читается без учёта регистра")
    func txtIsAccepted() {
        let outcome = VocabularyViewLogic.evaluateDrop([file("terms.TXT")])

        #expect(outcome.accepted == file("terms.TXT"))
        #expect(outcome.rejectionMessage == nil)
    }

    @Test("Файл .numbers отклоняется, и отказ называет нужный формат")
    func numbersIsRejected() throws {
        let outcome = VocabularyViewLogic.evaluateDrop([file("terms.numbers")])

        #expect(outcome.accepted == nil)
        let message = try #require(outcome.rejectionMessage)
        #expect(message.contains("csv"))
        #expect(message.contains("txt"))
        #expect(message.contains("terms.numbers"))
        #expect(!containsCyrillic(message))
    }

    @Test("Из пачки .numbers и .csv берётся .csv, но про отклонённый файл сказано вслух")
    func mixedBatchTakesSupportedFileAndStillReports() throws {
        let outcome = VocabularyViewLogic.evaluateDrop([file("terms.numbers"), file("terms.csv")])

        #expect(outcome.accepted == file("terms.csv"))
        let message = try #require(outcome.rejectionMessage)
        #expect(message.contains("terms.numbers"))
    }

    @Test("Из пачки нескольких подходящих берётся первый, а лишние не пропадают молча")
    func batchOfSupportedTakesFirst() throws {
        let outcome = VocabularyViewLogic.evaluateDrop([file("first.csv"), file("second.txt")])

        #expect(outcome.accepted == file("first.csv"))
        let message = try #require(outcome.rejectionMessage)
        #expect(message.contains("second.txt"))
        // Причина у лишнего файла своя — «за раз импортируется один», а не «формат не тот»:
        // сказать владельцу исправного .txt, что Kekoso читает .txt, значит запутать его.
        #expect(!message.contains("Kekoso reads"))
    }

    @Test("Неподходящий и лишний файлы в одной пачке объясняются каждый своей причиной")
    func mixedRejectionsAreExplainedSeparately() throws {
        let outcome = VocabularyViewLogic.evaluateDrop([
            file("first.csv"),
            file("sheet.numbers"),
            file("second.txt")
        ])

        #expect(outcome.accepted == file("first.csv"))
        let message = try #require(outcome.rejectionMessage)
        #expect(message.contains("sheet.numbers"))
        #expect(message.contains("second.txt"))
        #expect(message.contains("Kekoso reads"))
        #expect(message.contains("one file at a time"))
    }

    @Test("Пачка из одних неподходящих даёт непустой отказ")
    func batchOfUnsupportedIsRejected() throws {
        let outcome = VocabularyViewLogic.evaluateDrop([file("a.numbers"), file("b.pdf")])

        #expect(outcome.accepted == nil)
        let message = try #require(outcome.rejectionMessage)
        #expect(!message.isEmpty)
        #expect(message.contains("a.numbers"))
        #expect(message.contains("b.pdf"))
    }

    @Test("Пустая пачка не проходит молча: без принятого файла всегда есть текст отказа")
    func emptyBatchIsNeverSilent() {
        let outcome = VocabularyViewLogic.evaluateDrop([])

        #expect(outcome.accepted == nil)
        #expect(outcome.rejectionMessage?.isEmpty == false)
    }
}

// MARK: - Тексты

@Suite("Тексты экрана словаря")
struct VocabularyViewLogicTextTests {
    @Test("Тексты пустого состояния непусты и английские")
    func emptyStateTextsAreEnglish() {
        #expect(!VocabularyViewLogic.emptyStateTitle.isEmpty)
        #expect(!VocabularyViewLogic.emptyStateExplanation.isEmpty)
        #expect(!containsCyrillic(VocabularyViewLogic.emptyStateTitle))
        #expect(!containsCyrillic(VocabularyViewLogic.emptyStateExplanation))
    }

    @Test("Подпись про термин честно говорит, что слово уже распознано верно")
    func termCaptionTellsTheTruth() {
        let caption = VocabularyViewLogic.termCaption

        #expect(!caption.isEmpty)
        #expect(!containsCyrillic(caption))
        #expect(caption.lowercased().contains("already"))
        #expect(caption.lowercased().contains("spelling"))
    }

    /// Фраза под предпросмотром обязана не только назвать беду, но и сказать, что делать:
    /// «ничего не изменится» без продолжения оставляет человека там же, где и застало.
    @Test("Предупреждение о пустой правке называет беду и говорит, что делать")
    func previewWarningSaysWhatToDo() {
        let warning = VocabularyViewLogic.previewChangesNothing

        #expect(!warning.isEmpty)
        #expect(!containsCyrillic(warning))
        #expect(warning.lowercased().contains("nothing"))
        #expect(warning.lowercased().contains("type"))
    }
}

// MARK: - Примеры пустого состояния

/// Тесты примеров, которыми пустой словарь объясняет сам себя
/// (`VocabularyViewLogic.examples`).
///
/// Сьют существует ради одного теста — «примеры действительно что-то меняют». Пример,
/// который на самом деле не сработал бы, учит неправильному на первом же экране продукта,
/// и заметить это глазами невозможно: неработающий пример выглядит ровно так же, как
/// работающий. Проверить его может только настоящий движок замен.
@Suite("Примеры пустого состояния словаря")
struct VocabularyExamplesTests {
    @Test("Примеров ровно два — правописание и замена")
    func twoExamplesCoverBothKinds() throws {
        let examples = VocabularyViewLogic.examples

        #expect(examples.count == 2)
        #expect(try #require(examples.first).replacement.isEmpty)
        #expect(try #require(examples.last).replacement.isEmpty == false)
    }

    @Test("Тексты примеров английские")
    func exampleTextsAreEnglish() {
        for example in VocabularyViewLogic.examples {
            #expect(!example.title.isEmpty)
            #expect(!example.explanation.isEmpty)
            #expect(!containsCyrillic(example.title))
            #expect(!containsCyrillic(example.explanation))
            #expect(!containsCyrillic(example.word))
            #expect(!containsCyrillic(example.replacement))
        }
    }

    /// Главный тест сьюта: каждый пример прогоняется тем же движком, что и живая диктовка,
    /// и обязан дать видимую разницу. Термин, набранный строчными, провалил бы эту проверку —
    /// ровно та ловушка, о которой предупреждает `previewChangesNothing`.
    @Test("Каждый пример действительно меняет текст")
    func everyExampleActuallyChangesSomething() throws {
        for example in VocabularyViewLogic.examples {
            let preview = try #require(
                VocabularyPreviewLogic.preview(word: example.word, replacement: example.replacement),
                "пример «\(example.word)» не даёт предпросмотра"
            )

            #expect(!preview.changesNothing, "пример «\(example.word)» ничего не меняет")
        }
    }
}

// MARK: - Импорт и его фоновые задачи

/// Правило, по которому панель импорта решает судьбу результата фоновой задачи
/// (`VocabularyImportLogic`).
///
/// Панель здесь не поднимается: вью-тестов в проекте нет, и граница проходит по чистой функции —
/// той же, что у `VocabularyLossLogic`. Проверяется ровно гонка: разбор файла у предела в 4 МБ
/// идёт секунды, и всё это время человек волен бросить второй файл или уйти в другой раздел.
@Suite("Раздел словаря — фоновые задачи импорта")
struct VocabularyImportLogicTests {

    @Test("Каждый импорт получает своё поколение — иначе повторное перетаскивание файла не сделает ничего")
    func everyImportGetsItsOwnGeneration() {
        // Поколение — идентификатор `.task(id:)`. Опознавай панель работу по `URL`, второе
        // перетаскивание того же файла не изменило бы идентификатор, SwiftUI решил бы, что
        // задача та же, и разбор не начался бы вовсе.
        let first = VocabularyImportLogic.nextGeneration(after: nil)
        let second = VocabularyImportLogic.nextGeneration(after: first)

        #expect(first == 1)
        #expect(second > first)
    }

    @Test("Результат задачи, которую никто не обогнал, применяется")
    func currentResultIsApplied() {
        let generation = VocabularyImportLogic.nextGeneration(after: nil)

        #expect(VocabularyImportLogic.acceptsResult(generation: generation, current: generation))
    }

    @Test("Результат обогнанной задачи не применяется: он про файл, который человек уже заменил")
    func overtakenResultIsRejected() {
        // Первый файл ушёл в фон, человек тут же бросил второй. Задача первого возвращается
        // позже — и не имеет права ни записать словарь, ни напечатать отчёт: человек прочитал
        // бы итог первого импорта как итог второго и не узнал бы, что импортировалось на самом
        // деле. Ровно та гонка, ради которой поколение и заведено.
        let stale = VocabularyImportLogic.nextGeneration(after: nil)
        let current = VocabularyImportLogic.nextGeneration(after: stale)

        #expect(VocabularyImportLogic.acceptsResult(generation: stale, current: current) == false)
    }

    @Test("Когда панель ничего не ждёт, результат не применяется")
    func resultWithoutPendingImportIsRejected() {
        // `nil` означает ровно одно: ждать нечего — импорт уже применён, кончился отказом или
        // брошен вместе с разделом, из которого человек ушёл. Задача, вернувшаяся после этого,
        // дописала бы словарь за экран, которого нет.
        #expect(VocabularyImportLogic.acceptsResult(generation: 1, current: nil) == false)
    }
}
