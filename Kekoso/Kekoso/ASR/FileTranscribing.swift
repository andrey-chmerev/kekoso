//
//  FileTranscribing.swift
//  Kekoso
//

import Foundation

/// Абстракция файловой транскрибации — намеренно ОТДЕЛЬНАЯ от `ASREngine`
/// (диктовка вживую по хоткею), а не расширение его протокола.
///
/// Причина разведения — не архитектурный вкус, а изоляция от параллельной фичи
/// `models-library`, которая одновременно перестраивает `ASR/ASREngine.swift` и
/// `ASR/FluidAudioASREngine.swift` (добавляет `ASREngineFactory`, несколько
/// движков, `CompositeModelStore`, меняет сам протокол `ASREngine`). Расширение
/// существующего протокола дало бы не механический, а смысловой конфликт слияния:
/// файловый метод лёг бы на протокол, которого к моменту слияния уже не будет
/// (см. plan.md files-and-links, Decision Log «Развести ASR-слой с
/// models-library»). Единственная реализация — `FluidAudioFileTranscriber`,
/// полностью независимая от `FluidAudioASREngine` (свой `AsrManager`, своя
/// загрузка модели) — по той же причине.
///
/// `Sendable`: вызывается из фоновой очереди обработки файлов, вне главного
/// потока (тот же довод, что и у `ASREngine`, см. его doc-комментарий).
///
/// `nonisolated` — и это не косметика, а записанный урок соседнего протокола. Проект собирается
/// с `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, поэтому протокол без пометки изолируется
/// главным актором, а вместе с ним — **инициализаторы** конформящих акторов (`init` выводит
/// изоляцию из конформанса). Тогда `FileTranscriberFactory.make` — синхронная `nonisolated`
/// функция — конструирует транскрайбер в обход главного актора; компилятор сообщает об этом лишь
/// предупреждением, а в рантайме это падение (так и было у `ASREngine`, см. его
/// doc-комментарий). Транскрайберы — акторы, изоляция главным актором им не нужна вовсе.
nonisolated protocol FileTranscribing: Sendable {
    /// Распознаёт речь в аудиофайле по `fileAt`.
    ///
    /// - Parameters:
    ///   - fileAt: URL файла на диске. Декодирование и приведение к формату,
    ///     который понимает движок распознавания, — ответственность реализации
    ///     (в отличие от `ASREngine.transcribe`, который получает сэмплы уже
    ///     готовыми).
    ///   - language: необязательная подсказка языка — тот же смысл, что и в
    ///     `ASREngine.transcribe`.
    ///   - progress: колбэк доли выполнения в диапазоне [0, 1]. Вызывается на
    ///     длинных файлах; на коротких может не вызваться вовсе — вызывающая
    ///     сторона не должна полагаться на гарантированный хотя бы один вызов.
    /// - Returns: `Transcript`, чьи `segments` — по одному на токен модели
    ///   (не на слово и не на реплику субтитра — эта склейка на следующих
    ///   слоях, см. `WordTimingLogic`/`SubtitleLogic`), с таймкодами.
    /// - Throws: реализация решает сама, что бросать (см.
    ///   `FileTranscribingError` и `FluidAudioFileTranscriber`). Отмена
    ///   вызывающего `Task` (`Task.cancel()`) обязана прекращать распознавание.
    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript
}

/// Ошибки файловой транскрибации.
///
/// Отдельный тип от `ASREngineError`: реализация `FileTranscribing` не
/// разделяет состояние готовности с `ASREngine` (см. doc-комментарий
/// протокола выше) — нет отдельного шага `prepare()`, поэтому нет и
/// `.notPrepared`.
nonisolated enum FileTranscribingError: Error, Equatable {
    /// Загрузка/компиляция модели не удалась. `reason` — диагностика исходной
    /// ошибки библиотеки распознавания для логов.
    case prepareFailed(String)

    /// Распознавание завершилось ошибкой уже после успешной загрузки модели.
    case transcriptionFailed(String)
}

extension FileTranscribingError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .prepareFailed(let reason):
            return Localized.text("File transcriber failed to prepare: \(reason)")
        case .transcriptionFailed(let reason):
            return Localized.text("File transcription failed: \(reason)")
        }
    }
}
