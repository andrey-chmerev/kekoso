//
//  FluidAudioFileTranscriber.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Реализация `FileTranscribing` поверх FluidAudio
/// (`AsrManager.transcribe(_ url:decoderState:language:)`).
///
/// Намеренно НЕ переиспользует `FluidAudioASREngine` (свой `AsrManager`, своя
/// загрузка модели) — см. doc-комментарий `FileTranscribing`: оба файла
/// движка диктовки перестраивает параллельная фича `models-library`, и
/// зависимость отсюда на них воспроизвела бы конфликт, которого разведение
/// протоколов и реализаций избегает. Цена — дублирование пути загрузки модели
/// (`defaultModelsDirectory()`, тело `preparedManager()`) с `FluidAudioASREngine`;
/// это осознанная плата за развязку (plan.md, Decision Log «Развести ASR-слой
/// с models-library»), а не недосмотр.
///
/// Ключевые решения:
/// - **VAD не подключается нигде** (R13): `AsrManager.transcribe(_ url:...)`
///   сам не использует `VadManager`, и здесь он тоже не создаётся и не
///   вызывается — у VoiceInk VAD молча съел 94% текста на 168-секундной
///   записи (research.md Pitfalls 8).
/// - **Прогресс — через `transcriptionProgressStream`**, полученный ДО вызова
///   `transcribe`, а не через собственный счётчик по сэмплам: `AsrManager`
///   сам считает прогресс по чанкам, и его doc-комментарий прямо требует
///   подписаться на поток заранее — иначе первые чанки уйдут неуслышанными.
/// - **Отмена — не собственным флагом.** Чанковый путь FluidAudio
///   (`ChunkProcessor.process`) сам рассыпает `Task.checkCancellation()` между
///   чанками; достаточно, чтобы вызывающий `Task` был отменён —
///   `CancellationError` долетает из `AsrManager.transcribe` не обёрнутой
///   (см. `transcribe(fileAt:language:progress:)` ниже), поэтому она не
///   заворачивается в `FileTranscribingError`.
/// - **Дубли на швах чанков не постобрабатываются** (research.md Pitfalls 9)
///   — `AsrManager` уже сам решает эту проблему статистически
///   (`collapseSeamWordDuplicates`); вычищать текст здесь означало бы снести
///   настоящие запинки речи.
///
/// `actor`, а не `nonisolated struct`: держит переиспользуемый `AsrManager`
/// между вызовами `transcribe` (не перезагружать модель на каждый файл в
/// очереди), а мутируемое состояние обязано быть изолировано.
actor FluidAudioFileTranscriber: FileTranscribing {
    private let modelsDirectory: URL
    private let version: AsrModelVersion
    private let encoderPrecision: ParakeetEncoderPrecision

    private var manager: AsrManager?

    /// Каталог модели по умолчанию — тот же путь, что использует
    /// `FluidAudioASREngine.defaultModelsDirectory()` (не переиспользуется
    /// оттуда намеренно, см. doc-комментарий типа): `ModelStorage`-каталог,
    /// куда `FluidAudioModelStore` кладёт Parakeet v3. Не throwing-функция
    /// (нужна для значения параметра по умолчанию) — при невозможности
    /// определить Application Support откатывается на кэш FluidAudio, чтобы
    /// конструктор не падал молча.
    private nonisolated static func defaultModelsDirectory() -> URL {
        guard let storage = try? ModelStorage() else {
            return AsrModels.defaultCacheDirectory(for: .v3)
        }
        return storage.modelsDirectoryURL.appendingPathComponent(ModelDescriptor.parakeetTDTv3Int8.directoryName)
    }

    /// - Parameters:
    ///   - modelsDirectory: каталог с бандлами модели (по умолчанию —
    ///     `defaultModelsDirectory()`).
    ///   - version: версия модели Parakeet — ровно тем же приёмом, что в
    ///     `FluidAudioASREngine`: один тип обслуживает обе Parakeet-модели
    ///     каталога, а не заводится вторая реализация ради одного параметра.
    ///     Раньше здесь стояла жёсткая `.v3`, и файлы с записями созвонов
    ///     распознавались ею даже тогда, когда человек выбрал в библиотеке
    ///     другую модель.
    ///   - encoderPrecision: точность энкодера. По умолчанию `.int8` — тот же
    ///     осознанный выбор проекта, что и в `FluidAudioASREngine`.
    init(
        modelsDirectory: URL = FluidAudioFileTranscriber.defaultModelsDirectory(),
        version: AsrModelVersion = .v3,
        encoderPrecision: ParakeetEncoderPrecision = .int8
    ) {
        self.modelsDirectory = modelsDirectory
        self.version = version
        self.encoderPrecision = encoderPrecision
    }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        let manager = try await preparedManager()

        // Подписка ДО вызова transcribe — см. doc-комментарий типа. Поток не
        // обязан дойти до финального 1.0/finish (на коротких файлах AsrManager
        // прогресс вообще не эмитит), поэтому слушателя останавливаем сами
        // через defer, а не ждём естественного завершения потока.
        let progressStream = await manager.transcriptionProgressStream
        let progressTask = Task {
            for try await value in progressStream {
                progress(value)
            }
        }
        defer { progressTask.cancel() }

        // Слои декодера — у менеджера, а не дефолтом `make()`. С тех пор как очередь работает
        // на выбранной человеком модели, это уже не запас на будущее: у Parakeet TDT-CTC 110M
        // число слоёв другое, и с дефолтным состоянием CoreML отвергает его по форме — ровно
        // так эта модель падала на пути диктовки (см. `FluidAudioASREngine.transcribe`).
        var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        do {
            let result = try await manager.transcribe(
                url,
                decoderState: &decoderState,
                language: language.flatMap(\.fluidAudioLanguage)
            )
            return Transcript(text: result.text, segments: Self.segments(from: result))
        } catch let cancellation as CancellationError {
            // Не заворачивается в FileTranscribingError: вызывающая сторона
            // (будущая очередь, Task 11) должна отличать отменённую задачу от
            // упавшей (research.md Architecture — TranscriptionJob.state
            // .cancelled vs .failed).
            throw cancellation
        } catch {
            throw FileTranscribingError.transcriptionFailed(String(describing: error))
        }
    }

    /// Проверка модели ОБЯЗАТЕЛЬНА до `AsrModels.load`, и это единственная защита R13 на
    /// файловом пути — ровно тем же доводом, каким она обязательна у `WhisperKitASREngine`.
    ///
    /// `AsrModels.load` при неполной модели не падает: `ModelHub.loadModelsOnce` смотрит на
    /// процессный флаг `offlineMode` и, если тот снят, уходит скачивать недостающее с
    /// HuggingFace. А снят он бывает регулярно: `ModelDownloadScope.allowingNetwork` открывает
    /// окно на весь процесс, пока человек ставит любую модель в библиотеке. Очередь в это время
    /// живёт своей жизнью — папка-наблюдатель, восстановленные после перезапуска задачи,
    /// Services, «Открыть с помощью». Без этой проверки они попадали бы в окно и молча тянули
    /// сотни мегабайт: мимо библиотеки, мимо `ensureFreeSpace`, мимо прогресса и мимо главного
    /// обещания продукта.
    ///
    /// Два вопроса, а не один: `modelsExist` — все ли обязательные файлы на месте,
    /// `ModelLayoutCheck.isIntact` — дописано ли то, что лежит (см. её doc-комментарий).
    private func verifyModelIsInstalled() throws {
        guard AsrModels.modelsExist(
            at: modelsDirectory, version: version, encoderPrecision: encoderPrecision
        ), ModelLayoutCheck.isIntact(at: modelsDirectory) else {
            throw FileTranscribingError.prepareFailed(
                "speech model is not installed at \(modelsDirectory.path) — install it in Models library"
            )
        }
    }

    private func preparedManager() async throws -> AsrManager {
        if let manager {
            return manager
        }

        try verifyModelIsInstalled()

        do {
            let models = try await AsrModels.load(
                from: modelsDirectory,
                version: version,
                encoderPrecision: encoderPrecision
            )
            let newManager = AsrManager(config: .default, models: models)
            manager = newManager
            return newManager
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            throw FileTranscribingError.prepareFailed(String(describing: error))
        }
    }

    /// Тестовый хук: версия модели строкой — тем же приёмом и по той же причине, что
    /// `FluidAudioASREngine.versionIdentifierForTesting`: `KekosoTests` не линкует `FluidAudio`,
    /// и сопоставить `AsrModelVersion` по кейсу там нечем. Нужен `FileTranscriberFactoryTests`,
    /// чтобы проверить, что двум Parakeet-моделям каталога достаются разные версии.
    var versionIdentifierForTesting: String {
        switch version {
        case .v2: return "v2"
        case .v3: return "v3"
        case .tdtCtc110m: return "tdtCtc110m"
        case .tdtJa: return "tdtJa"
        }
    }

    /// Конверсия `ASRResult.tokenTimings` → наши `Segment` — единственное
    /// место во всём проекте, где типы FluidAudio (`ASRResult`,
    /// `TokenTiming`) существуют бок о бок с нашими (R14). Один сегмент на
    /// токен модели — склейка в слова и реплики субтитров делается
    /// следующими слоями (`WordTimingLogic`, `SubtitleLogic`), не здесь.
    private nonisolated static func segments(from result: ASRResult) -> [Segment] {
        (result.tokenTimings ?? []).map { timing in
            Segment(text: timing.token, startTime: timing.startTime, endTime: timing.endTime)
        }
    }
}
