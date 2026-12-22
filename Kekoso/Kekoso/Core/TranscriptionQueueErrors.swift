//
//  TranscriptionQueueErrors.swift
//  Kekoso
//

import Foundation

// MARK: - Ошибки исполнения задачи

/// Где именно остановилась обработка одной задачи — чтобы `JobState.failed(reason)` нёс
/// осмысленный текст, а не общее «что-то пошло не так».
nonisolated enum TranscriptionQueueRunError: Error, Equatable {
    /// Источник — ссылка, а загрузчика для неё пока нет: `YouTubeAudioSource` подключается
    /// отдельной задачей (Task 19), в очередь эта фича их пока не отдаёт.
    case linkSourceNotSupportedYet

    /// `MediaProbe` на файле, который уже стоял в очереди, отклонила его — например,
    /// файл удалили или переименовали за время ожидания своей очереди (см. Pitfalls).
    case mediaRejected(String)

    /// Распознавание успешно завершилось, но сохранить результат в `FileTranscriptStore`
    /// не удалось.
    case storageFailed(String)
}

extension TranscriptionQueueRunError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .linkSourceNotSupportedYet:
            return Localized.text("Link transcription is not available yet.")
        case .mediaRejected(let reason):
            return reason
        case .storageFailed(let reason):
            return reason
        }
    }
}
