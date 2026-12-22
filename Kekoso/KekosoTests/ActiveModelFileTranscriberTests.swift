//
//  ActiveModelFileTranscriberTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты выбора модели для файлового распознавания.
///
/// Проверяется ровно то, чего не было до 2026-08-29: файлы, ссылки и записи созвонов обязаны
/// распознаваться той моделью, которую человек выбрал активной, и обязаны замечать её смену
/// между задачами. Раньше очередь была прибита к Parakeet v3 навсегда, и никакая настройка на
/// это не влияла.
@Suite("Файловое распознавание на активной модели (ActiveModelFileTranscriber)")
struct ActiveModelFileTranscriberTests {
    /// Транскрайбер-заглушка: помнит, какой модели он принадлежит, и не трогает диск.
    private final class StubTranscriber: FileTranscribing, @unchecked Sendable {
        let modelIdentifier: String

        init(modelIdentifier: String) {
            self.modelIdentifier = modelIdentifier
        }

        func transcribe(
            fileAt url: URL,
            language: ASRLanguage?,
            progress: @escaping (Double) -> Void
        ) async throws -> Transcript {
            Transcript(text: modelIdentifier)
        }
    }

    /// Транскрайбер-заглушка, возвращающая полученную подсказку языка вместо текста, — им
    /// проверяется, какой язык доехал до движка.
    private final class LanguageEchoTranscriber: FileTranscribing, @unchecked Sendable {
        func transcribe(
            fileAt url: URL,
            language: ASRLanguage?,
            progress: @escaping (Double) -> Void
        ) async throws -> Transcript {
            Transcript(text: language?.code ?? "auto")
        }
    }

    private func makeLanguageTranscriber(
        modelLanguage: @escaping @Sendable (String) -> ASRLanguage?
    ) -> ActiveModelFileTranscriber {
        ActiveModelFileTranscriber(
            storage: makeStorage(),
            installedModels: { [.whisperLargeV3Turbo] },
            activeModelIdentifier: { ModelDescriptor.whisperLargeV3Turbo.identifier },
            modelLanguage: modelLanguage,
            makeTranscriber: { _, _ in LanguageEchoTranscriber() }
        )
    }

    /// Счётчик построек — им проверяется, что готовая модель не поднимается заново.
    private final class BuildCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() {
            lock.lock()
            value += 1
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private func makeStorage() -> ModelStorage {
        let baseDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ActiveModelFileTranscriberTests-\(UUID().uuidString)", isDirectory: true)
        return ModelStorage(baseDirectory: baseDirectory)
    }

    private func makeTranscriber(
        installed: [ModelDescriptor],
        active: @escaping @Sendable () -> String?,
        counter: BuildCounter = BuildCounter()
    ) -> ActiveModelFileTranscriber {
        ActiveModelFileTranscriber(
            storage: makeStorage(),
            installedModels: { installed },
            activeModelIdentifier: active,
            makeTranscriber: { model, _ in
                counter.increment()
                return StubTranscriber(modelIdentifier: model.identifier)
            }
        )
    }

    @Test("Распознаёт та модель, которая выбрана активной")
    func activeModelIsUsed() async throws {
        let transcriber = makeTranscriber(
            installed: [.parakeetTDTv3Int8Catalogued, .whisperLargeV3Turbo],
            active: { ModelDescriptor.whisperLargeV3Turbo.identifier }
        )

        let url = URL(fileURLWithPath: "/tmp/a.m4a")
        let result = try await transcriber.transcribe(fileAt: url, language: nil) { _ in }

        #expect(result.text == ModelDescriptor.whisperLargeV3Turbo.identifier)
    }

    @Test("Смена активной модели между задачами подхватывается на следующей же")
    func modelChangeIsPickedUp() async throws {
        // Изменяемый выбор — то, ради чего активная модель читается замыканием: снимок, взятый
        // при сборке графа, устарел бы к первой же смене модели в библиотеке.
        let selection = SelectionBox(identifier: ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier)
        let transcriber = makeTranscriber(
            installed: [.parakeetTDTv3Int8Catalogued, .senseVoiceSmallInt8],
            active: { selection.identifier }
        )
        let url = URL(fileURLWithPath: "/tmp/a.m4a")

        let first = try await transcriber.transcribe(fileAt: url, language: nil) { _ in }
        selection.identifier = ModelDescriptor.senseVoiceSmallInt8.identifier
        let second = try await transcriber.transcribe(fileAt: url, language: nil) { _ in }

        #expect(first.text == ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier)
        #expect(second.text == ModelDescriptor.senseVoiceSmallInt8.identifier)
    }

    @Test("Пока модель та же, она не поднимается заново")
    func sameModelIsReused() async throws {
        let counter = BuildCounter()
        let transcriber = makeTranscriber(
            installed: [.parakeetTDTv3Int8Catalogued],
            active: { ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier },
            counter: counter
        )
        let url = URL(fileURLWithPath: "/tmp/a.m4a")

        for _ in 0..<3 {
            _ = try await transcriber.transcribe(fileAt: url, language: nil) { _ in }
        }

        // Иначе каждая задача очереди заново грузила бы веса модели — секунды на файл и
        // гигабайты лишней работы на пакете.
        #expect(counter.count == 1)
    }

    @Test("Без установленных моделей задача падает с внятной причиной, а не молчит")
    func missingModelFailsClearly() async {
        let transcriber = makeTranscriber(installed: [], active: { nil })

        await #expect(throws: FileTranscribingError.self) {
            let url = URL(fileURLWithPath: "/tmp/a.m4a")
            _ = try await transcriber.transcribe(fileAt: url, language: nil) { _ in }
        }
    }

    @Test("Удалённая из библиотеки активная модель заменяется установленной, а не роняет очередь")
    func removedActiveModelFallsBack() async throws {
        // Человек удалил активную модель, идентификатор в настройках остался. `ActiveModelLogic`
        // на этот случай откатывается на первую установленную — очередь обязана поехать дальше.
        let transcriber = makeTranscriber(
            installed: [.whisperSmall],
            active: { "com.kekoso.model.that-was-removed" }
        )

        let url = URL(fileURLWithPath: "/tmp/a.m4a")
        let result = try await transcriber.transcribe(fileAt: url, language: nil) { _ in }

        #expect(result.text == ModelDescriptor.whisperSmall.identifier)
    }

    // MARK: - Язык модели как умолчание

    @Test("Задача без своего языка распознаётся языком, назначенным модели")
    func modelLanguageIsUsedWhenTheJobHasNone() async throws {
        let transcriber = makeLanguageTranscriber(modelLanguage: { _ in ASRLanguage(code: "de") })

        let result = try await transcriber.transcribe(
            fileAt: URL(fileURLWithPath: "/tmp/a.m4a"),
            language: nil
        ) { _ in }

        #expect(result.text == "de")
    }

    @Test("Язык, выбранный у строки очереди, перебивает язык модели")
    func jobLanguageOverridesTheModelLanguage() async throws {
        let transcriber = makeLanguageTranscriber(modelLanguage: { _ in ASRLanguage(code: "de") })

        let result = try await transcriber.transcribe(
            fileAt: URL(fileURLWithPath: "/tmp/a.m4a"),
            language: .russian
        ) { _ in }

        #expect(result.text == "ru")
    }

    @Test("Модель без назначенного языка распознаёт автоопределением")
    func autoStaysAutoWhenTheModelHasNoLanguage() async throws {
        let transcriber = makeLanguageTranscriber(modelLanguage: { _ in nil })

        let result = try await transcriber.transcribe(
            fileAt: URL(fileURLWithPath: "/tmp/a.m4a"),
            language: nil
        ) { _ in }

        #expect(result.text == "auto")
    }
}

/// Изменяемый выбор модели для теста смены — отдельным классом, чтобы замыкание видело
/// изменения, а не копию значения.
private final class SelectionBox: @unchecked Sendable {
    var identifier: String

    init(identifier: String) {
        self.identifier = identifier
    }
}
