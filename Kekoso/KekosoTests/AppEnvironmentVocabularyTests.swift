//
//  AppEnvironmentVocabularyTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты сборки приложения (`AppEnvironment`) в части словаря пользователя (Task 14, R3,
/// R26-R28, AC20).
///
/// Отдельный файл, а не очередная секция `AppEnvironmentTests`: тот файл вплотную подошёл к
/// лимиту в 500 строк, а словарь — самостоятельная история со своим подставным хранилищем и
/// своим набором бед (нечитаемый файл, отсутствующее хранилище, частичная потеря записей).
/// Дописывать её туда значило бы платить сокращением объяснений в тестах — ровно того, ради
/// чего эти объяснения писались.
@MainActor
@Suite("Сборка приложения (AppEnvironment) — словарь в конвейере диктовки")
struct AppEnvironmentVocabularyTests {
    // Хранилище словаря инжектируется тем же приёмом, что `capture` и `engineFactory`
    // в `AppEnvironmentTests`: без него проверять было бы нечего — в тестовом прогоне
    // настоящее хранилище намеренно не поднимается, а поднимать его нельзя (см. тест про
    // файл разработчика ниже).
    //
    // Наблюдаемая точка — `makeTextPostProcessor()`, ровно то значение, которое
    // `startCoordinator(engine:)` передаёт координатору параметром `postProcessor`. Живой
    // координатор здесь не поднять (нужен движок и Accessibility для хоткея), а сравнивать
    // словарь с самим собой мимо сборки — та же тавтология, за которую сняли прежний тест
    // про список устройств (REV-40).

    /// Подставное хранилище словаря: отдаёт заданные записи или бросает — второе нужно,
    /// чтобы проверить фейл-софт на повреждённом файле, который настоящий
    /// `VocabularyStore.load()` сигнализирует броском намеренно (см. его doc-комментарий).
    private nonisolated final class StubVocabularyStore: VocabularyStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [VocabularyEntry]
        private let loadError: Error?

        /// Сколько записей «не прочиталось» (R29). Отдаётся конвейеру вместе с записями —
        /// проверить нужно именно то, что сборка окружения на это число не смотрит.
        private let skippedCount: Int

        init(entries: [VocabularyEntry] = [], loadError: Error? = nil, skippedCount: Int = 0) {
            self.storage = entries
            self.loadError = loadError
            self.skippedCount = skippedCount
        }

        /// Подменяет содержимое «диска» — так тест изображает правку словаря на экране,
        /// после которой окружение обязано перечитать хранилище.
        func setEntries(_ entries: [VocabularyEntry]) {
            lock.lock()
            defer { lock.unlock() }
            storage = entries
        }

        func load() throws -> VocabularyLoad {
            if let loadError {
                throw loadError
            }
            lock.lock()
            defer { lock.unlock() }
            return VocabularyLoad(entries: storage, skippedCount: skippedCount)
        }

        func replaceAll(_ entries: [VocabularyEntry]) throws {
            setEntries(entries)
        }
    }

    @Test("словарь из хранилища доезжает до постобработки конвейера, а не оседает в хранилище")
    func vocabularyFromStoreReachesThePipeline() {
        let store = StubVocabularyStore(entries: [VocabularyEntry(word: "super whisper", replacement: "Superwhisper")])
        let environment = AppEnvironment(appState: AppState(), vocabularyStore: store)

        // Неразрывный пробел и двойные пробелы во входе — не украшение: они доказывают, что
        // словарь стоит в цепочке ПОСЛЕ нормализации пробелов, иначе многословная запись
        // молча не нашлась бы (R3, Pitfall 9).
        let processed = environment.makeTextPostProcessor().process(" use  super\u{00A0}whisper  now ")

        #expect(processed == "use Superwhisper now")
    }

    @Test("правка словаря доезжает до уже собранного конвейера после reloadVocabulary()")
    func reloadVocabularyReachesAlreadyAssembledPipeline() {
        let store = StubVocabularyStore()
        let environment = AppEnvironment(appState: AppState(), vocabularyStore: store)

        // Процессор берётся ДО правки — ровно как у живого координатора, который получил его
        // однажды при запуске и второй раз не пересобирается. Если бы окружение заряжало
        // словарь копией на каждую сборку цепочки, этот тест прошёл бы и на сломанном коде.
        let processor = environment.makeTextPostProcessor()
        #expect(processor.process("кот") == "кот")

        store.setEntries([VocabularyEntry(word: "кот", replacement: "пёс")])
        environment.reloadVocabulary()

        #expect(processor.process("кот") == "пёс", "иначе правка словаря доедет до диктовки только после перезапуска")
    }

    @Test("нечитаемый словарь не мешает ни сборке окружения, ни диктовке (R28, AC20)")
    func corruptedVocabularyDoesNotBreakAssemblyOrDictation() {
        let store = StubVocabularyStore(loadError: VocabularyStoreError.fileCorrupted)
        let environment = AppEnvironment(appState: AppState(), vocabularyStore: store)

        // Бросок хранилища гасится здесь, на стороне сборки: конвейер обязан работать и с
        // нечитаемым файлом — просто без замен. Ошибку на экран этот путь не выносит, иначе
        // человек увидел бы её при каждом запуске, ничего не сделав.
        #expect(environment.makeTextPostProcessor().process(" привет   мир ") == "привет мир")
        #expect(environment.appState.lastError == nil)
    }

    @Test("без хранилища словаря окружение всё равно собирается и диктует (R28, AC20)")
    func absentVocabularyStoreDegradesToNil() {
        // Тестовый прогон — та же ветка, что недоступный Application Support. Под флагом
        // словарь молчит по своей причине, отличной от очереди и апдейтера: он не заводит ни
        // расписания, ни сети — он ЧИТАЕТ настоящий `vocabulary.json` разработчика (а через
        // экран и переписывает его), и без флага этот сьют зависел бы от его содержимого.
        let environment = AppEnvironment(appState: AppState())
        let store: (any VocabularyStoring)? = environment.vocabularyStore

        #expect(store == nil)
        #expect(environment.makeTextPostProcessor().process(" привет   мир ") == "привет мир")
        #expect(environment.appState.lastError == nil)
    }

    @Test("частичная потеря записей не выключает словарь в конвейере (R28, AC20)")
    func partiallyLostVocabularyStillReachesThePipeline() {
        // Экран словаря на это число реагирует плашкой и блокировкой записи, а конвейер —
        // ничем: он обязан применять то, что прочиталось. Сваливать частичную потерю в тот же
        // фейл-софт, что и `fileCorrupted`, значило бы из-за одной битой записи молча выключить
        // человеку весь словарь на диктовке.
        let store = StubVocabularyStore(
            entries: [VocabularyEntry(word: "кот", replacement: "пёс")],
            skippedCount: 1
        )
        let environment = AppEnvironment(appState: AppState(), vocabularyStore: store)

        #expect(environment.makeTextPostProcessor().process("кот") == "пёс")
        #expect(environment.appState.lastError == nil)
    }

    @Test("сборка словаря не спрашивает лицензию (R27)")
    func vocabularyAssemblyHasNoLicenseGate() {
        // Что тест действительно доказывает: путь «хранилище → постобработчик → параметр
        // координатора» проходится целиком на окружении, где ничего не активировали, а сам
        // шов (`makeTextPostProcessor()`) лицензию не принимает и принять не может.
        // Подставить шпиона вместо `license` нельзя — он не инжектируется, поэтому «не читает
        // ни разу» здесь держится на типах, а не на счётчике вызовов. Видимость раздела
        // словаря при истёкшей лицензии — не сюда: это решает `MainWindowView`.
        let store = StubVocabularyStore(entries: [VocabularyEntry(word: "кот", replacement: "пёс")])
        let environment = AppEnvironment(appState: AppState(), vocabularyStore: store)

        #expect(environment.makeTextPostProcessor().process("кот") == "пёс")
    }
}
