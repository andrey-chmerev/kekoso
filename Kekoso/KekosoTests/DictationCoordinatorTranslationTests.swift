//
//  DictationCoordinatorTranslationTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Шаг перевода в `finishRecording()` — от отказа стартовать без настроенного переводчика
/// (R14, AC1) до доставленного перевода с трассой и оригиналом в истории (AC4) и отказа,
/// вставляющего оригинал (AC7, R18). Стенд — `Rig` (`DictationCoordinatorTestSupport.swift`),
/// переводчик-двойник — `MockTranslator` (`MockTranslator.swift`).
@MainActor
@Suite("Конвейер диктовки: шаг перевода")
struct DictationCoordinatorTranslationTests {
    private static func settings(model: String = "openrouter/free") -> TranslationSettings {
        TranslationSettings(sourceLanguage: nil, targetLanguage: ASRLanguage(code: "de"), model: model, prompt: nil)
    }

    // MARK: - AC1: перевод не настроен

    @Test("Keychain недоступен — отказ называет Keychain, а не зовёт добавить ключ (REV-24)")
    func keychainUnavailableRefusalNamesKeychain() async {
        let rig = Rig(translator: MockTranslator(log: CallLog()), translationReadiness: { .keychainUnavailable })

        await rig.coordinator.beginRecording(action: .translateDictation)

        #expect(rig.capture.startCallCount == 0)
        let announcement = rig.announcements.first ?? ""
        #expect(announcement.contains("Keychain"))
        #expect(announcement != TranslationLogic.notConfiguredMessage)
    }

    @Test("перевод не настроен — запись не начинается, а следом обычная диктовка работает")
    func translationNotConfiguredRefusesBeforeRecording() async {
        let rig = Rig() // ни `translator`, ни `translationReadiness` не заданы
        rig.engine.transcriptToReturn = Transcript(text: "привет")

        await rig.coordinator.beginRecording(action: .translateDictation)

        #expect(rig.capture.startCallCount == 0, "запись не должна начаться без переводчика")
        #expect(rig.announcements == [TranslationLogic.notConfiguredMessage])
        #expect(rig.appState.recordingState == .idle)

        await rig.coordinator.beginRecording()
        await rig.coordinator.finishRecording()

        #expect(rig.capture.startCallCount == 1, "обычная диктовка не должна пострадать от отказа перевода")
        #expect(rig.delivery.deliveredText == "привет")
    }

    // MARK: - REV-37: Keychain перестаёт читаться между стартом и доставкой

    /// Транзиентный сбой Keychain в конце сессии («ключ был на старте, но не прочитался на
    /// доставке») не должен говорить человеку «добавьте ключ», хотя ключ на месте. С REV-61
    /// настройки — снимок на нажатии, а ключ читает сам переводчик на каждый запрос
    /// (`OpenRouterTranslator.readAPIKey`, REV-52) — поэтому сбой приходит от него как
    /// `.keychainUnavailable`, и координатор обязан донести его текст, а не схлопнуть.
    @Test("Keychain недоступен на доставке — вставлен оригинал, отказ называет Keychain, не «добавьте ключ»")
    func keychainUnavailableAtDeliveryInsertsOriginalAndNamesKeychain() async throws {
        let rig = Rig(
            translator: MockTranslator(log: CallLog(), result: .failure(.keychainUnavailable)),
            translationReadiness: { .ready(Self.settings()) }
        )
        rig.engine.transcriptToReturn = Transcript(text: "привет")

        await rig.coordinator.beginRecording(action: .translateDictation)
        await rig.coordinator.finishRecording()

        let record = try #require(rig.history.appended.first)
        #expect(record.text == "привет", "оригинал не должен теряться")
        #expect(record.originalText == nil)
        let failureReason = try #require(record.translation?.failureReason, "причина отказа обязана быть записана")
        #expect(!failureReason.isEmpty)
        #expect(record.translation?.targetLanguage == Self.settings().targetLanguage.code)
        let announcement = try #require(rig.announcements.first)
        #expect(announcement.contains("Keychain"))
        #expect(announcement != TranslationLogic.notConfiguredMessage, "не «добавьте ключ» — ключ мог быть на месте")
    }

    // MARK: - REV-61 (R10): настройки — снимок на нажатии

    @Test("язык и модель, сменённые во время записи, не меняют начатую фразу — снимок на нажатии")
    func translationSettingsAreSnapshottedAtPress() async throws {
        let translator = MockTranslator(log: CallLog())
        let callCount = Box(0)
        let rig = Rig(
            translator: translator,
            translationReadiness: {
                callCount.value += 1
                let later = TranslationSettings(
                    sourceLanguage: nil, targetLanguage: ASRLanguage(code: "fr"), model: "vendor/other", prompt: nil
                )
                return .ready(callCount.value == 1 ? Self.settings() : later)
            }
        )
        rig.engine.transcriptToReturn = Transcript(text: "привет")

        await rig.coordinator.beginRecording(action: .translateDictation)
        await rig.coordinator.finishRecording()

        #expect(callCount.value == 1, "настройки читаются один раз — в момент нажатия")
        let request = try #require(translator.requests.first)
        #expect(request.targetLanguage == Self.settings().targetLanguage)
        #expect(request.model == Self.settings().model)
        #expect(rig.coordinator.sessionTranslationSettings == nil, "снимок живёт ровно на срок сессии")
    }

    // MARK: - REV-7: Keychain читается только для перевода

    @Test("обычная диктовка не читает translationReadiness, перевод — читает")
    func toggleRecordingSkipsTranslationSettingsLookup() async {
        let translator = MockTranslator(log: CallLog())
        let callCount = Box(0)
        let rig = Rig(
            translator: translator,
            translationReadiness: {
                callCount.value += 1
                return .ready(Self.settings())
            }
        )
        rig.engine.transcriptToReturn = Transcript(text: "привет")

        await rig.coordinator.beginRecording() // .toggleRecording
        await rig.coordinator.finishRecording()
        #expect(callCount.value == 0, "обычная диктовка не должна трогать Keychain (REV-7)")

        await rig.coordinator.beginRecording(action: .translateDictation)
        #expect(callCount.value == 1, "перевод обязан прочитать настройки при допуске")
        await rig.coordinator.finishRecording()
    }

    // MARK: - AC4: успешный перевод

    @Test("успешный перевод доставляет перевод, история хранит оригинал и трассу")
    func successfulTranslationDeliversTranslationAndKeepsOriginal() async throws {
        let translator = MockTranslator(
            log: CallLog(),
            result: .success(TranslationResult(text: "hallo welt", modelID: "mistralai/mistral-7b", cost: 0.001))
        )
        let rig = Rig(translator: translator, translationReadiness: { .ready(Self.settings()) })
        rig.engine.transcriptToReturn = Transcript(text: "  привет   мир ")

        await rig.coordinator.beginRecording(action: .translateDictation)
        await rig.coordinator.finishRecording()

        let record = try #require(rig.history.appended.first)
        #expect(record.text == "hallo welt")
        #expect(record.originalText == "привет мир", "оригинал в истории — уже причёсанный постобработкой")
        #expect(record.translation?.modelID == "mistralai/mistral-7b")
        #expect(record.translation?.failureReason == nil)
        #expect(rig.delivery.deliveredText == "hallo welt")
        #expect(rig.announcements.isEmpty, "успех перевода не объявляется отдельным сообщением")
    }

    // MARK: - AC13: обычная диктовка не трогает переводчик

    @Test(".toggleRecording не вызывает переводчик, даже когда он настроен")
    func toggleRecordingNeverCallsTranslator() async {
        let translatorLog = CallLog()
        let translator = MockTranslator(log: translatorLog)
        let rig = Rig(translator: translator, translationReadiness: { .ready(Self.settings()) })
        rig.engine.transcriptToReturn = Transcript(text: "привет")

        await rig.coordinator.beginRecording() // действие по умолчанию — .toggleRecording
        await rig.coordinator.finishRecording()

        #expect(translatorLog.entries.isEmpty, "журнал переводчика: \(translatorLog.entries)")
        #expect(rig.delivery.deliveredText == "привет")
    }

    // MARK: - AC7: отказ перевода вставляет оригинал (R18)

    @Test("отказ перевода по любой причине вставляет оригинал и объясняет её")
    func translationFailureInsertsOriginalAndAnnouncesReason() async throws {
        // REV-49: все 15 исходов `TranslationFailure`, не только пять сетевых/ключевых —
        // раньше список покрывал треть случаев, и регресс в ветке `.inputFlagged`/`.empty`/
        // `.refused`/`.truncated`/`.modelUnavailable` и так далее ничем не ловился на уровне
        // координатора (только у `TranslationResponseLogic` напрямую).
        let failures: [TranslationFailure] = [
            .notConfigured, .keychainUnavailable, .keyRejected, .noCredits,
            .freeQuotaExhausted(resetsAt: nil), .rateLimited(retryAfter: nil), .modelUnavailable("x"),
            .noProviderUnderPrivacy, .inputFlagged, .refused, .truncated, .empty, .network, .timeout, .server
        ]

        for failure in failures {
            let translator = MockTranslator(log: CallLog(), result: .failure(failure))
            let rig = Rig(translator: translator, translationReadiness: { .ready(Self.settings()) })
            rig.engine.transcriptToReturn = Transcript(text: "привет мир")

            await rig.coordinator.beginRecording(action: .translateDictation)
            await rig.coordinator.finishRecording()

            let record = try #require(rig.history.appended.first)
            #expect(record.text == "привет мир", "\(failure): оригинал не должен теряться")
            #expect(record.originalText == nil, "\(failure): originalText пуст при отказе")
            #expect(record.translation?.failureReason != nil, "\(failure)")
            #expect(rig.delivery.deliveredText == "привет мир", "\(failure)")
            #expect(rig.announcements == [TranslationResponseLogic.failureMessage(failure)], "\(failure)")
        }
    }

    // MARK: - AC14: повторный хоткей во время «зависшего» перевода

    @Test("хоткей во время зависшего перевода игнорируется — сессия одна, финал один")
    func hotkeyDuringHangingTranslationIsIgnored() async {
        let translator = MockTranslator(log: CallLog())
        translator.holdUntilSignaled()
        let rig = Rig(translator: translator, translationReadiness: { .ready(Self.settings()) })
        rig.engine.transcriptToReturn = Transcript(text: "привет")

        await rig.coordinator.beginRecording(action: .translateDictation)
        async let finish: Void = rig.coordinator.finishRecording()
        while translator.requestedTexts.isEmpty {
            await Task.yield()
        }

        await rig.coordinator.beginRecording()
        #expect(rig.capture.startCallCount == 1, "вторая запись не должна начаться поверх идущего перевода")

        translator.signal()
        await finish

        #expect(rig.appState.recordingState == .idle)
        #expect(rig.panel.log.filter { $0 == "hide" }.count == 1, "finishSession отработал ровно один раз")
    }

    // MARK: - AC15: постобработка (и словарь) отрабатывают до перевода

    @Test("постобработка идёт раньше перевода — переводчик получает уже причёсанный текст")
    func postProcessingRunsBeforeTranslation() async {
        let sharedLog = CallLog()
        let translator = MockTranslator(log: sharedLog)
        let spyPostProcessor = SpyPostProcessor(log: sharedLog)
        let rig = Rig(
            translator: translator,
            translationReadiness: { .ready(Self.settings()) },
            postProcessor: spyPostProcessor
        )
        rig.engine.transcriptToReturn = Transcript(text: "  привет   мир ")

        await rig.coordinator.beginRecording(action: .translateDictation)
        await rig.coordinator.finishRecording()

        #expect(sharedLog.entries == ["postProcessor", "translate"], "журнал: \(sharedLog.entries)")
        #expect(translator.requestedTexts == ["привет мир"])
    }

    /// REV-34: `SpyPostProcessor` выше доказывает только порядок вызовов, а не настоящую замену —
    /// цепочка могла бы, скажем, вызывать `VocabularyPostProcessor.process` и молча отбрасывать
    /// результат, и `postProcessingRunsBeforeTranslation` этого не заметила бы. Здесь стоит
    /// настоящий `VocabularyPostProcessor` с одной записью: переводчик обязан получить уже
    /// заменённое слово, а доставленный перевод — не пройти через словарь второй раз (тот
    /// заменил бы «кекосо» на «Kekoso» и в переводе тоже, если бы постобработка ошибочно шла
    /// после перевода, а не только до него).
    @Test("настоящий словарь заменяет слово до перевода и не трогает уже переведённый текст")
    func realVocabularyRewritesBeforeTranslationAndNotAfter() async {
        let vocabulary = VocabularyPostProcessor()
        vocabulary.reload(entries: [VocabularyEntry(word: "кекосо", replacement: "Kekoso")])
        let compositePostProcessor = CompositeTextPostProcessor([TextPostProcessor(), vocabulary])

        let translator = MockTranslator(
            log: CallLog(),
            // Возвращённый перевод намеренно несёт то же слово-триггер словаря в
            // непереведённом виде: если бы конвейер пропускал перевод через постобработку ещё
            // раз, оно ушло бы в «Kekoso», а доставленный текст обязан остаться как есть.
            result: .success(TranslationResult(text: "Hello, кекосо", modelID: "openrouter/free", cost: nil))
        )
        let rig = Rig(
            translator: translator,
            translationReadiness: { .ready(Self.settings()) },
            postProcessor: compositePostProcessor
        )
        rig.engine.transcriptToReturn = Transcript(text: "привет кекосо")

        await rig.coordinator.beginRecording(action: .translateDictation)
        await rig.coordinator.finishRecording()

        #expect(
            translator.requestedTexts == ["привет Kekoso"],
            "словарь обязан заменить слово до того, как текст уйдёт в перевод"
        )
        #expect(
            rig.delivery.deliveredText == "Hello, кекосо",
            "доставленный перевод не должен собираться словарём заново"
        )
    }

    // MARK: - Смена движка во время перевода

    @Test("смена модели во время перевода отказывает так же, как во время записи")
    func engineSwapIsRefusedWhileTranslationIsPending() async {
        let translator = MockTranslator(log: CallLog())
        translator.holdUntilSignaled()
        let rig = Rig(translator: translator, translationReadiness: { .ready(Self.settings()) })
        rig.engine.transcriptToReturn = Transcript(text: "привет")

        await rig.coordinator.beginRecording(action: .translateDictation)
        async let finish: Void = rig.coordinator.finishRecording()
        while translator.requestedTexts.isEmpty {
            await Task.yield()
        }

        #expect(rig.coordinator.beginEngineSwap() == false, "сессия ещё жива — перевод идёт")

        translator.signal()
        await finish
    }

    // MARK: - Проба онбординга (trialSink) обходит перевод

    @Test("проба онбординга идёт обычной диктовкой и не трогает переводчик")
    func trialSinkBypassesTranslationStep() async {
        let translatorLog = CallLog()
        let translator = MockTranslator(log: translatorLog)
        let rig = Rig(translator: translator, translationReadiness: { .ready(Self.settings()) })
        rig.engine.transcriptToReturn = Transcript(text: "привет")
        let sinkResult = Box<Result<String, ShortcutTrialFailure>?>(nil)
        rig.coordinator.trialSink = { sinkResult.value = $0 }

        await rig.coordinator.beginRecording() // проба — всегда .toggleRecording
        await rig.coordinator.finishRecording()

        #expect(translatorLog.entries.isEmpty)
        #expect(sinkResult.value != nil, "результат обязан дойти до пробы, а не потеряться в шаге перевода")
    }
}

/// Постобработчик-двойник — оборачивает настоящий `TextPostProcessor` и пишет в общий журнал,
/// чтобы AC15 мог сверить порядок «постобработка → перевод» по одному и тому же `CallLog`,
/// что и `MockTranslator`.
nonisolated final class SpyPostProcessor: TextPostProcessing {
    private let log: CallLog
    private let processor = TextPostProcessor()

    init(log: CallLog) {
        self.log = log
    }

    func process(_ text: String) -> String {
        log.record("postProcessor")
        return processor.process(text)
    }
}
