//
//  RecordingsViewLogic.swift
//  Kekoso
//

import Foundation

/// Чистая логика раздела Recordings: как называть запись, что писать в строке состояния и в
/// каком порядке показывать.
///
/// Отдельно от вёрстки по правилу проекта: то, что человек читает глазами, должно проверяться
/// тестами, а не разглядыванием экрана.
nonisolated enum RecordingsViewLogic {
    /// Заголовок записи — дата и время начала созвона.
    ///
    /// Именно момент начала, а не имя файла: у записи созвона имени нет, и единственное, чем
    /// человек её опознаёт в списке, — «тот разговор во вторник в 14:05».
    static func title(for recording: CallRecording, locale: Locale = Localized.locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: recording.startedAt)
    }

    /// Длительность в виде «1:02:33» или «7:14» — часы появляются только когда они есть.
    static func durationText(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// Строка состояния записи.
    static func statusText(for state: CallRecordingState) -> String {
        switch state {
        case .recording:
            return Localized.text("Recording…")
        case .transcribing(let progress):
            return Localized.text("Transcribing… \(Int((progress * 100).rounded()))%")
        case .ready:
            return Localized.text("Ready")
        case .failed(let reason):
            return reason
        }
    }

    /// Доля прогресса для полосы. `nil` — полосы быть не должно: у готовой и упавшей записи
    /// показывать нечего, а вечная полоса на месте читается как зависшая работа.
    static func progress(for state: CallRecordingState) -> Double? {
        switch state {
        case .transcribing(let value): return min(max(value, 0), 1)
        case .recording, .ready, .failed: return nil
        }
    }

    /// Можно ли сейчас работать с записью: копировать, выгружать, удалять.
    ///
    /// Пока идёт запись или распознавание — нельзя: копировать нечего, а удаление увело бы файл
    /// из-под пишущего в него захвата.
    static func isActionable(_ recording: CallRecording) -> Bool {
        !recording.state.isInProgress
    }

    /// Порядок показа — свежие первыми, как в очереди Transcribe и в истории.
    static func displayOrder(_ recordings: [CallRecording]) -> [CallRecording] {
        recordings.sorted { $0.startedAt > $1.startedAt }
    }

    /// Текст пустого состояния — объясняет, что делать, а не сообщает, что пусто.
    static var emptyStateTitle: String { Localized.text("No recordings yet") }
    static var emptyStateMessage: String {
        Localized.text("""
            Click Start Call Recording during a call, or use a shortcut from Configuration › Keyboard Shortcuts. \
            Kekoso records what you hear and what you say, and transcribes it here.
            """)
    }

    /// Совет про наушники — постоянная подсказка в разделе.
    ///
    /// Стоит на виду, а не в справке, потому что это единственное, чем человек может улучшить
    /// результат сам, и узнать об этом он должен **до** созвона, а не после. Kekoso вычитает эхо
    /// динамиков из микрофонной дорожки, но восстановить то, что эхо заглушило, не может: пока
    /// собеседник звучит из динамиков, тихая реплика человека физически тонет в его голосе.
    static var headphonesTip: String {
        Localized.text("""
            For the cleanest transcript, use headphones. Through speakers your microphone also hears \
            the other side, and Kekoso has to subtract that echo from your own track.
            """)
    }

    /// Одна строка ленты, как она читается в разделе и уезжает в буфер обмена: сторона и текст.
    static func lineText(_ line: CallTranscriptLine) -> String {
        "\(line.speakerLabel): \(line.text)"
    }
}
