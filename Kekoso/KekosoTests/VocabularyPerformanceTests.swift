//
//  VocabularyPerformanceTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Бюджет времени на применение словаря и мягкий потолок числа записей (R30, AC21).
///
/// **Почему тайминговый тест здесь честный, а не мигающий.** Замер времени — классический
/// кандидат в флейки, поэтому защита выстроена осознанно и на четырёх опорах:
///
/// 1. **Компиляция вынесена за замер.** Она в бюджет не входит по построению: `compile`
///    отделён от `apply` именно затем, чтобы результат кэшировался у `VocabularyPostProcessor`
///    и переживал множество расшифровок. В горячем пути диктовки живёт только `apply`.
/// 2. **Прогрев.** Первый прогон всегда самый дорогой — ленивая инициализация ICU, первое
///    касание страниц памяти, холодный кэш. Один непомеряемый `apply` до замера снимает
///    именно эту разовую стоимость, а не настоящую работу.
/// 3. **Медиана из 21 прогона, а не единичный замер.** Чтобы сдвинуть медиану, машине надо
///    притормозить больше чем в половине прогонов; одиночная вытесняющая планировщиком пауза
///    (сборка в соседнем окне, индексация Spotlight) её не двигает. Минимум брать нельзя —
///    он слишком оптимистичен и прячет регресс, среднее нельзя — его портит один выброс.
/// 4. **Два порога вместо одного.** Абсолютный (5 мс) — это буква AC21, и запас к нему
///    двукратный не на глаз: замер даёт ~0,03 мс на 500 записях, то есть больше сотни крат.
///    Такой запас шум не пробивает никогда — но он же означает, что абсолютный порог сам
///    по себе слеп к регрессу «компиляция вернулась в горячий путь»: компиляция словаря
///    из 500 записей стоит ~1,4 мс и в 5 мс укладывается (замерено). Поэтому рядом стоит
///    **относительный** порог: `apply` обязан быть кратно дешевле `compile` того же словаря.
///    Он самокалибруется под скорость машины — на медленной машине дорожают обе стороны
///    сразу, — и краснеет ровно тогда, когда компиляция протекает в применение.
///
/// Сьют помечен `.serialized`: Swift Testing по умолчанию гоняет тесты параллельно, а два
/// тайминговых теста, соревнующихся за одно ядро, мерили бы друг друга.
@Suite("Бюджет времени и потолок словаря (VocabularyLogic)", .serialized)
struct VocabularyPerformanceTests {
    // MARK: - Помощники

    /// Словарь, похожий на живой: кириллица, латиница и многословные записи вперемешку,
    /// длины разные. Однородный список из одинаковых по форме слов мерил бы не тот случай,
    /// ради которого написан бюджет.
    private func dictionary(count: Int) -> [VocabularyEntry] {
        (0..<count).map { index in
            switch index % 3 {
            case 0: VocabularyEntry(word: "бренд\(index)", replacement: "Бренд\(index)")
            case 1: VocabularyEntry(word: "brandname\(index)", replacement: "BrandName\(index)")
            default: VocabularyEntry(word: "составной термин \(index)", replacement: "Термин\(index)")
            }
        }
    }

    /// Реплика длины обычной диктовки, содержащая записи из словаря: замер обязан мерить
    /// работу, а не промах мимо словаря.
    private var typicalUtterance: String {
        """
        Я вчера настроил brandname7 и полвечера писал заметки про бренд411 в новом \
        редакторе, получилось довольно быстро и вполне удобно.
        """
    }

    /// Медиана из `runs` прогонов. Нечётное число прогонов — чтобы медиана была настоящим
    /// замером, а не полусуммой двух соседних.
    private func medianDuration(runs: Int = 21, of body: () -> Void) -> Duration {
        var samples: [Duration] = []
        samples.reserveCapacity(runs)
        for _ in 0..<runs { samples.append(ContinuousClock().measure(body)) }
        samples.sort()
        return samples[runs / 2]
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    // MARK: - Бюджет (R30, AC21)

    @Test("словарь из 500 записей применяется к типичной реплике не дольше 5 мс (AC21)")
    func fiveHundredEntriesFitTheBudget() throws {
        let compiled = try #require(VocabularyLogic.compile(dictionary(count: 500)))
        let text = typicalUtterance

        // Прогрев — он же проверка, что мерить будем настоящую замену, а не холостой проход.
        let warmed = VocabularyLogic.apply(compiled, to: text)
        #expect(warmed.contains("BrandName7"))
        #expect(warmed.contains("Бренд411"))

        let median = medianDuration { _ = VocabularyLogic.apply(compiled, to: text) }
        #expect(
            median <= .milliseconds(5),
            "применение словаря из 500 записей заняло \(milliseconds(median)) мс при бюджете 5 мс"
        )
    }

    @Test("применение кратно дешевле компиляции — компиляция не протекла в горячий путь")
    func applyStaysFarCheaperThanCompile() throws {
        let entries = dictionary(count: 500)
        let compiled = try #require(VocabularyLogic.compile(entries))
        let text = typicalUtterance
        _ = VocabularyLogic.apply(compiled, to: text)

        let compileMedian = medianDuration { _ = VocabularyLogic.compile(entries) }
        let applyMedian = medianDuration { _ = VocabularyLogic.apply(compiled, to: text) }

        // Двадцатикратный разрыв — константа, выведенная из замера, а не круглое число:
        // на чистом коде отношение 101–124x (пять прогонов, и 110–115x под шестикратной
        // нагрузкой на процессор), то есть до порога ещё впятеро. Проверено мутацией: если
        // вернуть компиляцию паттерна внутрь `apply`, отношение падает до 6x — уже красное,
        // хотя абсолютный порог такую мутацию пропускает (0,72 мс против бюджета 5 мс).
        //
        // Порог связывает две величины, поэтому у него есть и обратная сторона: если однажды
        // сама `compile` резко подешевеет, отношение упадёт без всякого регресса в `apply`.
        // Тогда константу надо перевывести замером, а не просто ослабить.
        #expect(
            applyMedian * 20 < compileMedian,
            """
            применение \(milliseconds(applyMedian)) мс против компиляции \
            \(milliseconds(compileMedian)) мс — компиляция похоже вернулась в горячий путь
            """
        )
    }

    // MARK: - Крупные и патологические словари

    @Test("словарь из 1200 записей компилируется целиком и применяется")
    func largeDictionaryCompiles() throws {
        let count = 1200
        #expect(count > 1000)
        #expect(count <= VocabularyLogic.maxCompiledEntries, "1200 записей не должны упираться в потолок")

        let compiled = try #require(VocabularyLogic.compile(dictionary(count: count)))
        #expect(compiled.replacements.count == count)

        let result = VocabularyLogic.apply(compiled, to: "тут есть brandname1189 и составной термин 1199 внутри")
        #expect(result.contains("BrandName1189"))
        #expect(result.contains("Термин1199"))
    }

    @Test("превышение мягкого предела усекает словарь, а не съедает время молча")
    func softLimitTruncatesDictionary() throws {
        let limit = VocabularyLogic.maxCompiledEntries
        let compiled = try #require(VocabularyLogic.compile(dictionary(count: limit + 25)))

        // Ровно потолок записей и ни одной сверх: усечение состоялось.
        #expect(compiled.replacements.count == limit)

        // Отбрасывается хвост в порядке добавления — значит первая запись работает,
        // а запись за потолком в текст не вмешивается вовсе.
        let survivor = VocabularyLogic.apply(compiled, to: "тут есть бренд0 внутри")
        #expect(survivor == "тут есть Бренд0 внутри")

        let dropped = VocabularyLogic.apply(compiled, to: "тут есть бренд\(limit + 24) внутри")
        #expect(dropped == "тут есть бренд\(limit + 24) внутри")

        // Сам факт усечения уходит в `os.Logger` (подсистема app.kekoso.Kekoso, категория
        // vocabulary) — чтение системного лога из теста дало бы медленную и капризную
        // проверку, поэтому здесь проверяется наблюдаемое поведение, а лог читается в Console.
    }

    @Test("потолок не срабатывает на реалистичном словаре")
    func softLimitDoesNotFireOnRealisticDictionary() throws {
        // Ориентир спецификации — 500 записей (AC21). Потолок обязан стоять кратно выше:
        // усечение — последняя линия обороны, а не рабочий режим.
        #expect(VocabularyLogic.maxCompiledEntries >= 2000)

        let compiled = try #require(VocabularyLogic.compile(dictionary(count: 500)))
        #expect(compiled.replacements.count == 500)
    }

    @Test("очень длинное искомое принимается и не ломает паттерн")
    func veryLongWordIsAccepted() throws {
        let longWord = String(repeating: "длинноеслово", count: 400)
        #expect(longWord.count > 4000)

        let compiled = try #require(
            VocabularyLogic.compile([VocabularyEntry(word: longWord, replacement: "Кратко")])
        )
        #expect(VocabularyLogic.apply(compiled, to: "перед \(longWord) после") == "перед Кратко после")
    }
}
