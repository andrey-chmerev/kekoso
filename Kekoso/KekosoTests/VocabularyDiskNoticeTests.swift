//
//  VocabularyDiskNoticeTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты на то, чем раздел словаря отвечает на беды своего файла: часть записей не прочиталась
/// (R29) и повторы по ключу схлопнулись при чтении (REV-5).
///
/// Сама вьюха здесь не поднимается — проверяются решения, которые она принимает не сама: пускать
/// ли запись на диск (`VocabularyLossLogic`), что при этом прочтёт человек (`VocabularyLossMessages`,
/// `VocabularyDuplicateMessages`) и доезжает ли беда до экрана вообще (`loadCollapsing(from:)`).
/// Ровно тот же приём, что у `VocabularyViewLogic`: решение о сохранности данных обязано
/// проверяться тестом, а не внимательным чтением `body`.
@Suite("Раздел словаря — беды файла словаря")
struct VocabularyDiskNoticeTests {
    /// Подставное хранилище: отдаёт заданное содержимое «файла». Диск здесь не нужен — проверяется
    /// путь чтения экраном, а не то, как хранилище разбирает JSON.
    private nonisolated struct StubStore: VocabularyStoring {
        let entries: [VocabularyEntry]
        var skippedCount = 0

        func load() throws -> VocabularyLoad {
            VocabularyLoad(entries: entries, skippedCount: skippedCount)
        }

        func replaceAll(_ entries: [VocabularyEntry]) throws {}
    }

    private func entry(_ word: String, _ replacement: String) -> VocabularyEntry {
        VocabularyEntry(word: word, replacement: replacement, source: .manual)
    }

    @Test("целый словарь пишется без всяких подтверждений")
    func intactVocabularyWritesWithoutAcknowledgement() {
        #expect(VocabularyLossLogic.allowsWriting(skippedCount: 0, collapsedCount: 0, isAcknowledged: false))
    }

    @Test("непоказанная потеря блокирует запись: replaceAll закрепил бы её навсегда")
    func unacknowledgedLossBlocksWriting() {
        // Это и есть суть починки. Раньше пропущенная запись была видна только логу: человек
        // правил любое другое слово, `replaceAll` укладывал урезанный словарь поверх файла,
        // и запись, которую ещё можно было вытащить текстовым редактором, исчезала навсегда.
        #expect(VocabularyLossLogic.allowsWriting(skippedCount: 1, collapsedCount: 0, isAcknowledged: false) == false)
        #expect(VocabularyLossLogic.allowsWriting(skippedCount: 12, collapsedCount: 0, isAcknowledged: false) == false)
    }

    @Test("после подтверждения человек пишет словарь дальше, без потерянных записей")
    func acknowledgedLossAllowsWriting() {
        // Блокировка не наказание, а пауза: раздел работает целиком, и один щелчок возвращает
        // ему право писать. Иначе человек с одной битой записью не смог бы добавить ни слова,
        // пока не полез в файл руками.
        #expect(VocabularyLossLogic.allowsWriting(skippedCount: 1, collapsedCount: 0, isAcknowledged: true))
    }

    @Test("человеку называется число потерянных записей, а не факт потери")
    func explanationNamesHowManyEntriesWereLost() {
        let one = VocabularyLossMessages.explanation(skippedCount: 1)
        let many = VocabularyLossMessages.explanation(skippedCount: 12)

        // Число — то, по чему человек решает, лезть ли в файл редактором: одна запись и
        // двенадцать требуют разных усилий.
        #expect(one.contains("1 entry"))
        #expect(many.contains("12 entries"))
        // И обе фразы обязаны сказать главное: файл ещё цел, а сохранение его перепишет.
        #expect(one.contains("untouched"))
        #expect(many.contains("untouched"))
    }

    @Test("отказ записи не выдаётся за поломку диска")
    func writeBlockedMessageDoesNotBlameTheDisk() {
        let text = VocabularyLossMessages.writeBlocked

        // «Не удалось сохранить» здесь было бы враньём: диск в порядке, Kekoso сам не стал
        // писать. Поэтому названы оба выхода из положения, а не одна беда.
        #expect(text.contains("Reload File"))
        #expect(text.contains("Save Anyway"))
    }

    // MARK: - Повторы по ключу (REV-5)

    @Test("Схлопнутый повтор доезжает до экрана числом, а не одной строчкой в логе")
    @MainActor
    func collapsedDuplicateReachesTheScreen() throws {
        // Суть починки: схлопывание происходит на чтении молча, а первая же посторонняя правка
        // зовёт `replaceAll` с уже урезанным списком — и перекрытая строка исчезает из файла
        // навсегда. Пока о ней знал только лог, человек об этом узнать не мог.
        let store = StubStore(entries: [entry("OpenAI", "первая"), entry("openai", "вторая")])

        let loaded = try VocabularyView.loadCollapsing(from: store)

        #expect(loaded.entries.count == 1)
        #expect(loaded.collapsedCount == 1)
        // Потерянное при разборе от этого не меняется: беды разные, и одно число на обе
        // заставило бы плашку говорить про файл то, чего в нём нет.
        #expect(loaded.skippedCount == 0)
    }

    @Test("Словарь без повторов не порождает новостей на пустом месте")
    @MainActor
    func vocabularyWithoutDuplicatesReportsNothing() throws {
        let store = StubStore(entries: [entry("кот", "пёс"), entry("кит", "слон")])

        let loaded = try VocabularyView.loadCollapsing(from: store)

        #expect(loaded.collapsedCount == 0)
        #expect(loaded.entries.count == 2)
    }

    @Test("Схлопнутый повтор не блокирует запись — в отличие от непрочитанной записи")
    func collapsedDuplicatesDoNotBlockWriting() {
        // Решение принято явно и проверяется тестом, а не оставлено молчанием: перекрытая запись
        // не участвовала в диктовке и до схлопывания (`compile` применяет последнюю с этим
        // ключом), поэтому теряется строка в файле, о которой человеку уже сказано плашкой,
        // а не работающее поведение. Запирать за это весь раздел значило бы предупреждать
        // одинаково громко о разном по тяжести — и приучать закрывать предупреждения не читая.
        #expect(VocabularyLossLogic.allowsWriting(skippedCount: 0, collapsedCount: 12, isAcknowledged: false))
        // А вот непрочитанная запись блокирует по-прежнему, сколько бы повторов ни было рядом.
        #expect(VocabularyLossLogic.allowsWriting(skippedCount: 1, collapsedCount: 12, isAcknowledged: false) == false)
    }

    @Test("Человеку называется число схлопнутых повторов и цена сохранения")
    func duplicateExplanationNamesNumberAndCost() {
        let one = VocabularyDuplicateMessages.explanation(collapsedCount: 1)
        let many = VocabularyDuplicateMessages.explanation(collapsedCount: 12)

        #expect(one.contains("1 entry"))
        #expect(many.contains("12 entries"))
        // Главное в обеих фразах: файл ещё цел, а сохранение перепишет его без повторов —
        // иначе плашка сообщала бы новость, из которой не следует ни одного решения.
        #expect(one.contains("untouched"))
        #expect(many.contains("untouched"))
        #expect(one.lowercased().contains("saving"))
    }
}
