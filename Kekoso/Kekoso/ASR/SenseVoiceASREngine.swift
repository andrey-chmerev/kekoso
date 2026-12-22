//
//  SenseVoiceASREngine.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Реализация `ASREngine` поверх FluidAudio `SenseVoiceManager` (SenseVoiceSmall, FunAudioLLM/
/// Alibaba, CoreML) — второй движок в каталоге моделей рядом с `FluidAudioASREngine` (Task 10).
///
/// Ключевые решения:
/// - **int8-энкодер**: `ModelCatalogue.senseVoiceSmallInt8` заявляет каталог именно с int8-
///   вариантом весов на диске — движок обязан грузить ту же точность, иначе `modelsExist`
///   установщика и фактическая загрузка здесь разойдутся.
/// - **модель — из каталога `ModelStorage`, не из кэша FluidAudio**: та же причина, что и у
///   `FluidAudioASREngine` (см. его doc-комментарий про Task 15/17) — `SenseVoiceModels.load(from:)`
///   принимает произвольный каталог, и им обязан быть тот, куда фактически кладёт модель
///   установщик приложения, а не приватный `modelsRootDirectory()` библиотеки.
/// - **`transcribe(audio:)` возвращает голый `String`**: `SenseVoiceManager` не даёт таймкодов
///   сегментов (CTC-декодер без сегментации) — заворачивается в `Transcript(text:)` без `segments`,
///   как и у Parakeet до появления таймкодов.
/// - **пустая расшифровка — не ошибка**: тишина или короткий шум дают пустую строку CTC-декодера;
///   это валидный результат (Edge Case ресерча), а не сигнал сбоя — тот же контракт, что и у
///   `FluidAudioASREngine`.
actor SenseVoiceASREngine: ASREngine {
    /// Каталог с уже выгруженными CoreML-бандлами модели (см. `SenseVoiceModels.load(from:precision:)`).
    private let modelsDirectory: URL
    private let encoderPrecision: SenseVoiceEncoderPrecision

    private let readyFlag = LockedFlag()
    private var manager: SenseVoiceManager?

    /// Тестовый шов: подменяет реальный вызов `SenseVoiceManager.transcribe(audio:)`.
    /// `@Sendable` обязателен — свойство хранится в actor и вызывается изнутри него;
    /// без явной изоляции замыкание, обёрнутое вокруг изолированного метода, молча теряет
    /// аргумент на границе актора (записанный анти-паттерн проекта). Используется только
    /// через `prepareForTesting(transcribing:)`, реальный `prepare()` его не трогает.
    private var transcribingOverride: (@Sendable ([Float]) async throws -> String)?

    nonisolated var isReady: Bool {
        readyFlag.value
    }

    /// Освобождает менеджер модели и снимает готовность (R11). Тот же приём, что у
    /// `FluidAudioASREngine`: держатель CoreML-моделей отпускается, и память возвращается
    /// системе до того, как `switchModel(to:)` поднимет следующий движок.
    ///
    /// Тестовый шов сбрасывается вместе с менеджером — иначе выгруженный движок продолжал бы
    /// «распознавать» подменённым замыканием.
    func unload() async {
        manager = nil
        transcribingOverride = nil
        readyFlag.value = false
    }

    /// Каталог модели по умолчанию: `ModelStorage`-путь, куда установщик кладёт SenseVoiceSmall
    /// (`ModelCatalogue.senseVoiceSmallInt8`). Не throwing-функция (нужна для значения параметра
    /// по умолчанию) — если `ModelStorage()` не может определить Application Support (крайне
    /// маловероятно на реальной машине), собирает эквивалентный путь во временном каталоге вручную:
    /// в отличие от Parakeet, FluidAudio не публикует API дефолтного кэша для SenseVoice
    /// (`SenseVoiceModels.modelsRootDirectory()` приватен), так что откатиться на него нельзя.
    private nonisolated static func defaultModelsDirectory() -> URL {
        guard let storage = try? ModelStorage() else {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("FluidAudio", isDirectory: true)
                .appendingPathComponent("Models", isDirectory: true)
                .appendingPathComponent(Repo.senseVoiceSmall.folderName, isDirectory: true)
        }
        return storage.modelsDirectoryURL.appendingPathComponent(Repo.senseVoiceSmall.folderName)
    }

    /// - Parameters:
    ///   - modelsDirectory: каталог с бандлами модели (по умолчанию — каталог `ModelStorage`,
    ///     куда установщик кладёт SenseVoiceSmall, см. `defaultModelsDirectory()`).
    ///   - encoderPrecision: точность энкодера. По умолчанию `.int8` — точность, которую
    ///     заявляет каталог (`ModelCatalogue.senseVoiceSmallInt8`).
    init(
        modelsDirectory: URL = SenseVoiceASREngine.defaultModelsDirectory(),
        encoderPrecision: SenseVoiceEncoderPrecision = .int8
    ) {
        self.modelsDirectory = modelsDirectory
        self.encoderPrecision = encoderPrecision
    }

    func prepare() async throws {
        if readyFlag.value {
            return
        }

        do {
            let models = try SenseVoiceModels.load(from: modelsDirectory, precision: encoderPrecision)
            let newManager = SenseVoiceManager(models: models)
            try await warmUp(newManager)

            manager = newManager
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
            let text = try await performTranscription(samples)
            return Transcript(text: text)
        } catch let cancellation as CancellationError {
            // Отмена — не сбой распознавания, и заворачивать её в `transcriptionFailed`
            // значило бы показать человеку ошибку там, где он сам всё и остановил (тот же
            // довод, что и в `FluidAudioFileTranscriber.transcribe(fileAt:language:progress:)`).
            throw cancellation
        } catch {
            throw ASREngineError.transcriptionFailed(String(describing: error))
        }
    }

    /// Режет клип на окна по 30 с с перекрытием и склеивает распознанное
    /// (`SenseVoiceChunkingLogic`).
    ///
    /// CoreML-препроцессор SenseVoice принимает от 0.2 до 30 секунд за раз и всё, что длиннее,
    /// отвергает целиком, — в отличие от соседних движков, где нарезку берёт на себя библиотека
    /// (FluidAudio для Parakeet, WhisperKit для Whisper). Пока нарезки здесь не было, диктовка
    /// длиннее получаса секунд падала на `transcriptionFailed`.
    ///
    /// Окна идут последовательно, а не параллельно: модель и так самая быстрая в каталоге
    /// (сотни крат реального времени), а параллельные CoreML-прогоны на одном энкодере дерутся
    /// за ANE и дают выигрыш меньше, чем стоят по памяти.
    private func performTranscription(_ samples: [Float]) async throws -> String {
        let windows = SenseVoiceChunkingLogic.windows(sampleCount: samples.count)
        guard !windows.isEmpty else { return "" }

        var texts: [String] = []
        texts.reserveCapacity(windows.count)

        for window in windows {
            // Отмена между окнами: длинная запись — это секунды работы, и человек, отменивший
            // задачу, не должен ждать её конца.
            try Task.checkCancellation()
            let chunk = SenseVoiceChunkingLogic.padded(Array(samples[window]))
            texts.append(try await transcribeWindow(chunk))
        }

        return SenseVoiceChunkingLogic.merge(texts)
    }

    /// Одно окно — через тестовый шов либо через менеджер модели.
    private func transcribeWindow(_ samples: [Float]) async throws -> String {
        if let transcribingOverride {
            return try await transcribingOverride(samples)
        }
        guard let manager else {
            throw ASREngineError.notPrepared
        }
        return try await manager.transcribe(audio: samples)
    }

    /// Холостой прогон на тишине сразу после загрузки моделей — та же причина, что и у
    /// `FluidAudioASREngine.warmUp(_:)`: первый вызов компилирует CoreML-модели, без прогрева
    /// этой ценой расплачивалась бы первая диктовка пользователя.
    private func warmUp(_ manager: SenseVoiceManager) async throws {
        let sampleCount = ASRConstants.minimumRequiredSamples(forSampleRate: ASRConstants.sampleRate) * 2
        let silence = [Float](repeating: 0, count: sampleCount)
        _ = try await manager.transcribe(audio: silence)
    }
}

extension SenseVoiceASREngine {
    /// Тестовый шов: минует `prepare()` и реальные веса модели — сразу переводит движок
    /// в готовое состояние с подменённым распознаванием. Нужен, чтобы покрыть контракт
    /// «пустая расшифровка не бросает» (Task 10) без CoreML-моделей на диске, аналогично
    /// тому, как `ASREngineTests` не гоняет реальное распознавание Parakeet без весов.
    func prepareForTesting(transcribing override: @escaping @Sendable ([Float]) async throws -> String) {
        transcribingOverride = override
        readyFlag.value = true
    }
}
