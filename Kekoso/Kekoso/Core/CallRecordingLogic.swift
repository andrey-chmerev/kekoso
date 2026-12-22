//
//  CallRecordingLogic.swift
//  Kekoso
//

import Foundation

/// Чем закончилось распознавание обеих дорожек записи.
nonisolated enum CallTranscriptionOutcome: Equatable {
    /// Есть что показать: лента собрана хотя бы из одной дорожки.
    case ready(lines: [CallTranscriptLine], language: String?)

    /// Не получилось ничего: обе дорожки провалились. Строка — причина для человека.
    case failed(String)
}

/// Чистые решения записи созвона: что считать состоявшейся записью, как считать общий прогресс
/// и что делать, когда одна из двух дорожек не распозналась.
///
/// Вынесено из `CallRecordingCoordinator` по правилу проекта: решения, которые видит человек,
/// обязаны проверяться тестами без живого звука, движка распознавания и файловой системы.
nonisolated enum CallRecordingLogic {
    /// Короче этого запись не считается состоявшейся.
    ///
    /// Три секунды — не про качество звука, а про случайное нажатие: человек задел назначенное
    /// сочетание, тут же нажал снова, и в разделе навсегда осталась карточка с двумя секундами
    /// тишины, которую он должен удалять руками.
    static let minimumMeaningfulDuration: TimeInterval = 3

    /// Стоит ли вообще сохранять запись такой длительности.
    static func isWorthKeeping(duration: TimeInterval) -> Bool {
        duration >= minimumMeaningfulDuration
    }

    /// Во что превращается запись, застигнутая выходом приложения посреди работы. `nil` —
    /// состояние выхода не пережило ничего и трогать его нельзя.
    ///
    /// Состояние записи лежит на диске, а всё, что вело её вперёд, — в памяти процесса: канал
    /// завершения дорожки открывается постановкой в очередь (`enqueue(_:completion:)`), а
    /// незаконченный набор дорожек ждёт в `pendingTranscripts`. Процесс уходит — уходят оба, и
    /// запись остаётся на диске «распознаётся, 0%» навсегда. Очередь свои задачи переживает
    /// (`TranscriptionQueue.init` поднимает их из хранилища), но доехать им уже некуда: колбэка,
    /// который вписал бы результат в запись, в восстановленной задаче нет.
    ///
    /// Хуже того, в этом состоянии у записи нет ни одного действия: раздел показывает меню и
    /// удаление только у той, с которой «можно работать» (`RecordingsViewLogic.isActionable`),
    /// — то есть человек не может ни повторить, ни убрать её. Поле 2026-09-01: пять таких
    /// карточек, включая двухчасовую, и ни одной кнопки на них.
    ///
    /// Поэтому — `.failed` с прямым текстом: у упавшей записи действия появляются, и «Transcribe
    /// Again» ставит дорожки в очередь заново. Автоматически перезапускать распознавание на
    /// старте нельзя: на двухчасовом разговоре это часы работы движка, которых человек не
    /// просил, — и он должен решать это сам, видя, чем именно всё кончилось.
    static func interruptedState(from state: CallRecordingState) -> CallRecordingState? {
        switch state {
        case .recording:
            // Запасной вариант для старых M4A и для сбоя до первого аудиопакета.
            // У новых дорожек координатор сначала проверяет целые пакеты ADTS.
            return .failed(Localized.text("Kekoso quit while this call was still recording."))
        case .transcribing:
            return .failed(Localized.text("Transcription stopped when Kekoso quit. Transcribe again to finish it."))
        case .ready, .failed:
            return nil
        }
    }

    /// Общий прогресс распознавания записи по прогрессу обеих дорожек.
    ///
    /// Среднее, а не минимум: минимум показывал бы ноль всё время, пока вторая дорожка ждёт
    /// своей очереди (движок один и распознаёт строго по очереди), то есть половину времени
    /// полоса стояла бы на месте при идущей работе.
    /// Задержка старта, о которой человеку нужно сказать.
    ///
    /// Между нажатием и первым сэмплом проходит время: Core Audio поднимает тап, собирает
    /// агрегат и заводит ввод-вывод. Обычно это доли секунды, но с Bluetooth-гарнитурой бывает
    /// иначе — полем 2026-08-29 на AirPods первый буфер пришёл через **12,3 секунды**, и всё,
    /// что человек говорил до него, не записано. Молчать об этом нельзя: снаружи это выглядит
    /// как «начало разговора пропало», причём без единой ошибки.
    ///
    /// Две секунды — граница между «не заметил» и «сказал целую фразу в пустоту».
    static let noticeableStartDelay: TimeInterval = 2

    /// Стоит ли предупредить о задержке старта.
    static func shouldReportStartDelay(_ delay: TimeInterval) -> Bool {
        delay >= noticeableStartDelay
    }

    static func progress(system: Double?, microphone: Double?) -> Double {
        let values = [system, microphone].compactMap { $0 }
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    /// Собирает итог по результатам обеих дорожек.
    ///
    /// Правило несимметричное и намеренно такое: **одна уцелевшая дорожка — это результат**, а не
    /// повод объявить запись провалившейся. Половина разговора лучше, чем ничего, и человек
    /// увидит по меткам сторон, какой половины не хватает. Провал объявляется, только когда не
    /// осталось ни одной.
    static func outcome(
        system: [FileTranscriptSegment]?,
        microphone: [FileTranscriptSegment]?,
        language: String?
    ) -> CallTranscriptionOutcome {
        guard system != nil || microphone != nil else {
            return .failed(Localized.text("Neither track could be transcribed."))
        }

        let lines = CallTranscriptMergeLogic.merge(
            microphone: microphone ?? [],
            system: system ?? []
        )
        return .ready(lines: lines, language: language)
    }

    /// Какие дорожки записи нужно ставить в очередь распознавания.
    ///
    /// Только те, у которых есть файл: если микрофон отвалился в начале созвона, его дорожки
    /// нет вовсе, и ставить задачу на несуществующий файл значило бы показать человеку упавшую
    /// задачу вместо честного «микрофона в этой записи нет».
    static func tracksToTranscribe(from trackURLs: [RecordingTrack: URL]) -> [(RecordingTrack, URL)] {
        RecordingTrack.allCases.compactMap { track in
            trackURLs[track].map { (track, $0) }
        }
    }
}
