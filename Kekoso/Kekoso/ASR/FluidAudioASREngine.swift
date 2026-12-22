//
//  FluidAudioASREngine.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Реализация `ASREngine` поверх FluidAudio (NVIDIA Parakeet TDT v3, CoreML).
///
/// Ключевые решения (см. Task 13):
/// - **batch, не streaming**: используется `AsrManager.transcribe(_:decoderState:language:)`
///   (сэмплы целиком за один вызов). Streaming-пути FluidAudio на момент написания
///   имеют открытые баги с потерей слов; push-to-talk диктовке batch подходит лучше
///   и проще, и быстрее.
/// - **int8, не int4**: энкодер compute-bound, а не bandwidth-bound — int4 медленнее
///   int8 и вдвое хуже по WER. Экономия 147 МБ на диске того не стоит.
/// - **офлайн — явным флагом библиотеки** (`ModelHub.offlineMode`), а не тем, что
///   приложение «просто не ходит в сеть». Выставляется в `init`, до первого
///   обращения к любому загрузчику FluidAudio, как требует документация библиотеки.
/// - **аудио передаётся как есть**: `transcribe` не парсит WAV/PCM руками — сэмплы
///   должны быть уже приведены к моно 16 кГц Float32 вызывающей стороной
///   (например, через `AudioConverter` FluidAudio, если источник — файл/буфер).
actor FluidAudioASREngine: ASREngine {
    /// Каталог с уже выгруженными CoreML-бандлами модели (см. `AsrModels.load(from:)`).
    /// По умолчанию — НЕ кэш FluidAudio (`AsrModels.defaultCacheDirectory`), а каталог, куда
    /// `FluidAudioModelStore.download(_:progress:)` фактически кладёт модель:
    /// `ModelStorage.modelsDirectoryURL/<ModelDescriptor.parakeetTDTv3Int8.directoryName>`
    /// (`Models.noindex/parakeet-tdt-0.6b-v3`). Раньше здесь стоял дефолт FluidAudio, из-за
    /// чего движок искал модель не там, куда её кладёт установщик приложения (Task 15,
    /// 17.08.2026) — это и есть дефект стыка, ради которого переделывалась загрузка модели.
    private let modelsDirectory: URL
    private let version: AsrModelVersion
    private let encoderPrecision: ParakeetEncoderPrecision

    private let readyFlag = LockedFlag()
    private var manager: AsrManager?

    nonisolated var isReady: Bool {
        readyFlag.value
    }

    /// Каталог модели по умолчанию: `ModelStorage`-путь, куда `FluidAudioModelStore` кладёт
    /// Parakeet v3. Не throwing-функция (нужна для значения параметра по умолчанию) — если
    /// `ModelStorage()` не может определить Application Support (крайне маловероятно на
    /// реальной машине), откатывается на кэш FluidAudio, чтобы конструктор не падал молча.
    private nonisolated static func defaultModelsDirectory() -> URL {
        guard let storage = try? ModelStorage() else {
            return AsrModels.defaultCacheDirectory(for: .v3)
        }
        return storage.modelsDirectoryURL.appendingPathComponent(ModelDescriptor.parakeetTDTv3Int8.directoryName)
    }

    /// - Parameters:
    ///   - modelsDirectory: каталог с бандлами модели (по умолчанию — каталог `ModelStorage`,
    ///     куда `FluidAudioModelStore` кладёт Parakeet TDT v3, см. `defaultModelsDirectory()`).
    ///   - version: версия модели Parakeet (`.v3`/`.tdtCtc110m`/…) — параметризует один и тот же
    ///     движок для обеих Parakeet-моделей каталога (`ASREngineFactory`, Task 14), а не заводит
    ///     вторую реализацию ради одного параметра `AsrModels.load(from:version:encoderPrecision:)`.
    ///   - encoderPrecision: точность энкодера. По умолчанию `.int8` — сознательный
    ///     выбор проекта, см. заголовок типа.
    init(
        modelsDirectory: URL = FluidAudioASREngine.defaultModelsDirectory(),
        version: AsrModelVersion = .v3,
        encoderPrecision: ParakeetEncoderPrecision = .int8
    ) {
        self.modelsDirectory = modelsDirectory
        self.version = version
        self.encoderPrecision = encoderPrecision

        // Офлайн — флагом библиотеки (R13), а не дисциплиной "мы просто не ходим в сеть".
        // Выставляется до любых обращений к загрузчикам FluidAudio, как того требует
        // документация ModelHub.offlineMode. Управляемое снятие флага на время загрузки —
        // через `ModelDownloadScope.allowingNetwork(_:)` (R7, Pitfall 1). Дублирует вызов из
        // `AppEnvironment.init` намеренно: движок может быть создан и в обход сборки
        // приложения (тесты, превью), а идемпотентность вызова это позволяет.
        ModelDownloadScope.enableOfflineMode()
    }

    func prepare() async throws {
        if readyFlag.value {
            return
        }

        do {
            let models = try await AsrModels.load(
                from: modelsDirectory,
                version: version,
                encoderPrecision: encoderPrecision
            )

            let newManager = AsrManager(config: .default, models: models)
            try await warmUp(newManager)

            manager = newManager
            readyFlag.value = true
        } catch {
            throw ASREngineError.prepareFailed(String(describing: error))
        }
    }

    func transcribe(_ samples: [Float], language: ASRLanguage?) async throws -> Transcript {
        guard readyFlag.value, let manager else {
            throw ASREngineError.notPrepared
        }

        // Число слоёв LSTM спрашиваем у самого менеджера, а не берём дефолт `make()`.
        // Дефолт — 2 слоя (v2/v3), и на Parakeet TDT-CTC 110M, где слой один, CoreML отвергал
        // состояние формы (2 × 1 × 640) при ожидаемой (1 × 1 × 640): модель качалась, была
        // видна в библиотеке, а `prepare()` падал всегда. `decoderLayerCount` описывает
        // фактически загруженные веса, а не то, что мы думаем о версии, — поэтому спрашиваем
        // его, а не выводим из `version`.
        var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        do {
            let result = try await manager.transcribe(
                samples,
                decoderState: &decoderState,
                language: language.flatMap(\.fluidAudioLanguage)
            )
            return Transcript(text: result.text)
        } catch {
            throw ASREngineError.transcriptionFailed(String(describing: error))
        }
    }

    /// Сбрасывает менеджер и флаг готовности (R11) — та же точка выгрузки, что и
    /// `WhisperKitASREngine.unload()`, но без библиотечного метода отгрузки: `AsrManager`
    /// FluidAudio такого не предоставляет, единственное затратное состояние — сам объект
    /// `manager` (держит CoreML-модели), и его отпускает присвоение `nil`.
    func unload() async {
        manager = nil
        readyFlag.value = false
    }

    /// Холостой прогон на тишине сразу после загрузки моделей: первый вызов
    /// `AsrManager.transcribe` компилирует CoreML-модели (секунды на диске без
    /// закэшированного `.mlmodelc`-компилята) — без прогрева этой ценой
    /// расплачивалась бы первая диктовка пользователя.
    private func warmUp(_ manager: AsrManager) async throws {
        let sampleCount = ASRConstants.minimumRequiredSamples(forSampleRate: ASRConstants.sampleRate) * 2
        let silence = [Float](repeating: 0, count: sampleCount)
        var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        _ = try await manager.transcribe(silence, decoderState: &decoderState, language: nil)
    }
}

extension FluidAudioASREngine {
    /// Тестовый хук: виден ли снаружи включённый офлайн-режим FluidAudio.
    /// Существует, чтобы `ASREngineTests` мог проверить установку флага
    /// (R13), не линкуя модуль `FluidAudio` напрямую в тестовый таргет —
    /// `KekosoTests` не имеет `FluidAudio` в своей Frameworks build phase.
    static var isOfflineModeEnabled: Bool {
        ModelHub.offlineMode
    }

    /// Тестовый хук: версия модели в виде строки, а не значения `AsrModelVersion` — нужен
    /// `ASREngineFactoryTests`, чтобы проверить, что фабрика параметризует один и тот же тип
    /// движка разными версиями для двух Parakeet-моделей каталога (Task 14). Строка, а не сам
    /// enum: `KekosoTests` не линкует `FluidAudio` напрямую (см. `isOfflineModeEnabled`), и
    /// матчинг по кейсу `AsrModelVersion` там недоступен ("Enum case ... not available due to
    /// missing import of defining module 'FluidAudio'"). Тот же приём, что и `stableIdentifier`
    /// в `ModelMetadata.swift`, только зеркалом здесь — там `private`, недоступен снаружи файла.
    var versionIdentifierForTesting: String {
        switch version {
        case .v2: return "v2"
        case .v3: return "v3"
        case .tdtCtc110m: return "tdtCtc110m"
        case .tdtJa: return "tdtJa"
        }
    }
}

/// Соответствие языку FluidAudio (`Language` — фильтр токенов по алфавиту в joint-декодере v3).
///
/// `nil` для языка, у которого такого фильтра нет: `Language` перечисляет только письменности,
/// которые библиотека умеет различать (латиница, кириллица, греческий), и его тридцать кейсов
/// — не список языков Parakeet, а список доступных фильтров. Отсутствие фильтра означает
/// «распознавай без ограничения по алфавиту», а не отказ распознавать.
///
/// Объявление одно на оба адаптера FluidAudio (движок диктовки и файловый транскрайбер).
/// Раньше их было два — одинаковый `switch`, скопированный в соседний файл, потому что здесь
/// он был `private`; копия существовала ровно до тех пор, пока соответствие было таблицей.
/// Теперь это подстановка `rawValue`, и второй экземпляр её был бы вторым местом, где её можно
/// починить по-разному.
nonisolated extension ASRLanguage {
    var fluidAudioLanguage: Language? {
        Language(rawValue: code)
    }
}
