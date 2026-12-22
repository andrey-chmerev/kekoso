//
//  WhisperKitASREngine.swift
//  Kekoso
//

import FluidAudio
import Foundation
import WhisperKit

/// Реализация `ASREngine` поверх `WhisperKit` (OpenAI Whisper, argmax-oss-swift) — третий движок
/// в каталоге моделей рядом с `FluidAudioASREngine` и `SenseVoiceASREngine` (Task 12).
///
/// Ключевые решения:
/// - **`modelFolder`/`tokenizerFolder` — общая константа с установщиком (Task 11), не второй
///   литерал.** `WhisperKitConfig.modelFolder` — `String?` (путь к каталогу весов конкретного
///   варианта), `tokenizerFolder` — `URL?` (общий каталог `ModelStorage`, тот же `downloadBase`,
///   что использует `WhisperKitInstaller`) — типы разные, и оба вычисляются функциями
///   установщика (`WhisperKitInstaller.weightsDirectory(for:in:)`), а не собственными путями
///   движка. Разъехавшиеся пути — ровно тот дефект стыка, который тест обязан ловить.
/// - **`verify` установщика — обязателен ДО конструирования `WhisperKit`, и это единственная
///   защита R13 на этом пути.** `WhisperKit.loadTokenizerIfNeeded()` при промахе локального
///   кэша молча уходит на HuggingFace (`ModelUtilities.loadTokenizer`) — офлайн-флага,
///   аналогичного `ModelHub.offlineMode` FluidAudio, у WhisperKit нет. Единственная защита —
///   не дать `WhisperKit` вообще подняться, если `tokenizer.json` не лежит там, где его первым
///   делом ищет `loadTokenizerIfNeeded` (см. doc-комментарий `WhisperKitInstaller`).
/// - **один клип — `transcribe(audioArray:decodeOptions:)`, не `transcribe(audioArrays:)`.**
///   Второй метод принимает `[[Float]]` (батч клипов) и возвращает `[[TranscriptionResult]?]` —
///   не тот контракт, что нужен для одного клипа диктовки (см. Task 12 в `plan.md`, ошибка была
///   в `research.md`, исправлена здесь).
/// - **тексты `[TranscriptionResult]` склеиваются без разделителя.** WhisperKit возвращает по
///   одному элементу на внутреннее окно нарезки длинного клипа; каждый текст уже начинается
///   с пробела, унаследованного от токенизации Whisper (см. `TextDecoder.swift`) — склейка через
///   `joined()` без вставки собственного пробела не даёт задвоения пробелов между окнами.
/// - **пустая расшифровка — не ошибка**: как и у `FluidAudioASREngine`/`SenseVoiceASREngine`,
///   тишина/короткий шум дают пустой массив текстов, склеивающийся в `Transcript(text: "")`.
actor WhisperKitASREngine: ASREngine {
    private let model: ModelDescriptor
    private let installer: WhisperKitInstaller

    /// Путь к каталогу весов конкретного варианта — общая точка правды с установщиком
    /// (`WhisperKitInstaller.weightsDirectory(for:in:)`), не собственный литерал движка.
    private let modelFolder: String

    /// Общий каталог `ModelStorage`, куда установщик кладёт и веса, и токенайзер — тот же
    /// `downloadBase`, что видит `WhisperKitInstaller.verify`/`install`. Не `private`: тест
    /// обязан свериться с константой установщика, а не довериться двум литералам, которые
    /// случайно совпали.
    let tokenizerFolder: URL

    private let readyFlag = LockedFlag()
    private var whisperKit: WhisperKit?

    /// Тестовый шов: подменяет реальный вызов `WhisperKit.transcribe(audioArray:decodeOptions:)`.
    /// Возвращает массив текстов — так же, как `[TranscriptionResult]` в реальном пути, — чтобы
    /// покрыть склейку нескольких результатов в один `Transcript` без весов модели на диске.
    /// `@Sendable` обязателен: свойство хранится в actor и вызывается изнутри него — без явной
    /// изоляции замыкание, обёрнутое вокруг изолированного метода, молча теряет аргумент на
    /// границе актора (записанный анти-паттерн проекта). Используется только через
    /// `prepareForTesting(transcribing:)`, реальный `prepare()` его не трогает.
    private var transcribingOverride: (@Sendable ([Float]) async throws -> [String])?

    nonisolated var isReady: Bool {
        readyFlag.value
    }

    /// Каталог модели по умолчанию: `ModelStorage`-путь целиком, без собственного подкаталога —
    /// в отличие от `FluidAudioASREngine`/`SenseVoiceASREngine`, здесь это не деталь одной
    /// модели, а общий `downloadBase`, который `WhisperKitInstaller` использует для ЛЮБОГО
    /// варианта Whisper (второго хранилища установщик не заводит, см. его doc-комментарий).
    /// Не throwing-функция (нужна для значения параметра по умолчанию) — если `ModelStorage()`
    /// не может определить Application Support (крайне маловероятно на реальной машине),
    /// откатывается на эквивалентный путь во временном каталоге.
    private nonisolated static func defaultModelsDirectory() -> URL {
        guard let storage = try? ModelStorage() else {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("Kekoso", isDirectory: true)
                .appendingPathComponent("Models.noindex", isDirectory: true)
        }
        return storage.modelsDirectoryURL
    }

    /// - Parameters:
    ///   - model: описание варианта Whisper из каталога (`ModelCatalogue`). По умолчанию —
    ///     `large-v3-turbo`, флагман семейства.
    ///   - modelsDirectory: общий каталог `ModelStorage`, куда установщик кладёт веса и
    ///     токенайзер (по умолчанию — `defaultModelsDirectory()`).
    ///   - fileManager: используется установщиком для структурной проверки `verify`.
    init(
        model: ModelDescriptor = .whisperLargeV3Turbo,
        modelsDirectory: URL = WhisperKitASREngine.defaultModelsDirectory(),
        fileManager: FileManager = .default
    ) {
        self.model = model
        self.installer = WhisperKitInstaller(
            storage: ModelStorage(baseDirectory: modelsDirectory, fileManager: fileManager),
            fileManager: fileManager
        )
        self.modelFolder = WhisperKitInstaller.weightsDirectory(for: model, in: modelsDirectory).path
        self.tokenizerFolder = modelsDirectory
    }

    func prepare() async throws {
        if readyFlag.value {
            return
        }

        do {
            // R13: единственная защита на пути Whisper — успешный verify ДО конструирования
            // WhisperKit. Токенайзер, не найденный локально, WhisperKit докачивает молча —
            // не дать движку подняться без него значит не дать шанса уйти в сеть вовсе.
            try installer.verify(model)

            let config = WhisperKitConfig(modelFolder: modelFolder, tokenizerFolder: tokenizerFolder, download: false)
            let kit = try await WhisperKit(config)
            try await warmUp(kit)

            whisperKit = kit
            readyFlag.value = true
        } catch {
            throw ASREngineError.prepareFailed(String(describing: error))
        }
    }

    func transcribe(_ samples: [Float], language: ASRLanguage?) async throws -> Transcript {
        guard readyFlag.value else {
            throw ASREngineError.notPrepared
        }

        do {
            let texts = try await performTranscription(samples, language: language)
            return Transcript(text: texts.joined())
        } catch {
            throw ASREngineError.transcriptionFailed(String(describing: error))
        }
    }

    /// Выгружает модель через `WhisperKit.unloadModels()` (см. doc-комментарий типа) и сбрасывает
    /// готовность. Идемпотентен: повторный вызов или вызов без поднятого движка (например, после
    /// `prepareForTesting`) не падает.
    ///
    /// Не объявлен в `ASREngine` — протокол ещё не требует `unload()` (появится в Task 14), но
    /// сигнатура уже совпадает с будущим требованием протокола.
    func unload() async {
        if let whisperKit {
            await whisperKit.unloadModels()
        }
        whisperKit = nil
        readyFlag.value = false
    }

    private func performTranscription(_ samples: [Float], language: ASRLanguage?) async throws -> [String] {
        if let transcribingOverride {
            return try await transcribingOverride(samples)
        }
        guard let whisperKit else {
            throw ASREngineError.notPrepared
        }

        let decodeOptions = WhisperDecodingLogic.options(for: language)
        let results = try await whisperKit.transcribe(audioArray: samples, decodeOptions: decodeOptions)
        return results.map { $0.text }
    }

    /// Холостой прогон на тишине сразу после загрузки моделей — та же причина, что и у соседей:
    /// первый вызов компилирует CoreML-модели, без прогрева этой ценой расплачивалась бы первая
    /// диктовка пользователя.
    private func warmUp(_ kit: WhisperKit) async throws {
        let sampleCount = ASRConstants.minimumRequiredSamples(forSampleRate: ASRConstants.sampleRate) * 2
        let silence = [Float](repeating: 0, count: sampleCount)
        _ = try await kit.transcribe(audioArray: silence, decodeOptions: DecodingOptions())
    }
}

extension WhisperKitASREngine {
    /// Тестовый шов: минует `prepare()` и реальные веса модели — сразу переводит движок
    /// в готовое состояние с подменённым распознаванием. Нужен, чтобы покрыть контракт
    /// «пустая расшифровка не бросает» и склейку нескольких результатов без CoreML-моделей
    /// на диске, аналогично `SenseVoiceASREngine.prepareForTesting(transcribing:)`.
    func prepareForTesting(transcribing override: @escaping @Sendable ([Float]) async throws -> [String]) {
        transcribingOverride = override
        readyFlag.value = true
    }
}
