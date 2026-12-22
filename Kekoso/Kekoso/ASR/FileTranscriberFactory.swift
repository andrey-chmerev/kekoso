//
//  FileTranscriberFactory.swift
//  Kekoso
//

import Foundation

/// Сопоставляет запись каталога с реализацией `FileTranscribing` — брат-близнец
/// `ASREngineFactory`, только для файлов, ссылок и записей созвонов.
///
/// Две фабрики, а не одна, потому что и протокола два: диктовка получает сэмплы и отдаёт текст
/// под курсор, файловый путь получает URL и отдаёт текст с таймкодами. Разведены они намеренно
/// (см. doc-комментарий `FileTranscribing`), и сводить их обратно ради экономии одного файла
/// значило бы отменить то решение.
nonisolated enum FileTranscriberFactory {
    /// - Parameters:
    ///   - model: запись каталога (`ModelCatalogue.all`), для которой нужен транскрайбер.
    ///   - storage: хранилище моделей — та же точка правды о путях, что у `ASREngineFactory`.
    static func make(for model: ModelDescriptor, storage: ModelStorage) -> FileTranscribing {
        let modelDirectory = storage.modelsDirectoryURL.appendingPathComponent(model.directoryName)

        switch model.family {
        case .parakeet(let version):
            return FluidAudioFileTranscriber(modelsDirectory: modelDirectory, version: version)
        case .senseVoice:
            return SenseVoiceFileTranscriber(modelsDirectory: modelDirectory)
        case .whisper:
            // Как и в `ASREngineFactory`: Whisper получает общий каталог хранилища, а не
            // подкаталог модели — путь весов он вычисляет сам через установщик.
            return WhisperKitFileTranscriber(model: model, modelsDirectory: storage.modelsDirectoryURL)
        }
    }
}
