//
//  TranscriptionQueue+Execution.swift
//  Kekoso
//

import Foundation
import os

/// Исполнение задач очереди — вынесено из `TranscriptionQueue.swift` отдельным файлом:
/// в основном файле остаются состав очереди, постановка и отмена, здесь — весь путь одной
/// задачи от подготовки звука до записи расшифровки.
extension TranscriptionQueue {
    // MARK: - Исполнение

    /// Берёт в работу следующую `.waiting`-задачу, если очередь сейчас простаивает.
    /// Вызывается после каждого структурного изменения (постановка, завершение, отмена) —
    /// это единственная точка, где решается, что делать дальше.
    ///
    /// Гасит и `enqueue()` посреди диктовки (Task 27, R10, R32): без этой проверки он тут же
    /// поднял бы `.waiting`-задачу заново — та же гонка, от которой паузу и заводили.
    func processNext() {
        if let appState, appState.recordingState != .idle { return }
        startNextJob()
    }

    /// Старт следующей `.waiting`-задачи без проверки `appState` — её делает `processNext()`.
    /// `.resume` в `applyDictationAction(_:)` идёт этим, безусловным, путём напрямую: у него
    /// проверка не просто лишняя, а даёт неверный ответ (см. комментарий там).
    func startNextJob() {
        guard runningTask == nil, let next = TranscriptionQueueLogic.nextJob(in: jobs) else { return }

        // Причина остановки принадлежит одному прогону — по наследству не передаётся.
        stopReason = nil

        // Хендл задачи заводится ДО того, как она объявлена активной, и это не косметика.
        // `applyDictationAction(.pauseActiveJob)` решает, есть ли что останавливать, по
        // `runningTask != nil`; при обратном порядке между «задача уже активна» и «хендл уже
        // есть» оставалось окно, а внутри него — запись `queueStore.save(jobs)` на диск.
        // Нажатие хоткея, попавшее в это окно, не находило `runningTask`, не выставляло
        // причину и не отменяло ничего: пауза терялась молча, а остановка потом засчитывалась
        // терминальной — вместе с уборкой временных файлов, которые пауза обязана сохранять
        // (REV-2, R31). Под общим прогоном тестов окно раскрывалось до наблюдаемого размера.
        //
        // Тело `Task` не начнёт выполняться раньше, чем `startNextJob()` вернёт управление:
        // оно изолировано тем же `MainActor`, на котором мы сейчас находимся.
        runningJobID = next.id
        runningTask = Task { @MainActor [weak self] in
            await self?.run(next)
        }

        apply(next.id) { TranscriptionQueueLogic.begin($0) }
        queueStore.save(jobs)

        // Открывает новый пакет для уведомителя (R29): опустение очереди после этой задачи
        // снова может дать сводное уведомление, даже если за предыдущий пакет оно уже уходило.
        notifier?.queueDidBecomeBusy()
    }

    /// Ведёт одну задачу от начала до терминального состояния. Двухфазный прогресс (R9):
    /// подготовка — здесь это повторная проверка файла через `MediaProbe` (см. её вызов ниже
    /// про «зачем ещё раз»), распознавание — `transcriber.transcribe`.
    private func run(_ job: TranscriptionJob) async {
        // Отличает паузу ради диктовки (Task 27) от обычной отмены: обе останавливают
        // `runningTask` одним `Task.cancel()`, а не флагом — распознаётся по `appState` в
        // момент перехвата `CancellationError` ниже. Локальная переменная одного вызова
        // `run(_:)`, не хранимое поле объекта — новый постоянный флаг паузы не заводится.
        var pausedForDictation = false
        // Замер фаз (см. `TranscriptionTiming.swift`): без него «долго» остаётся ощущением,
        // по которому нельзя выбрать, что чинить — подготовку или распознавание.
        let jobTimer = PhaseTimer()
        let prepareTimer = PhaseTimer()
        do {
            let (url, duration) = try await prepareAudio(for: job)
            let prepareElapsed = prepareTimer.elapsed
            // Момент, в который длительность файла становится известна (R29) — самое раннее
            // место, где вообще можно решить, «длинный» ли он: до постановки в очередь его
            // длительность не измерена (см. doc-комментарий `prepareAudio`), а измерять её
            // синхронно при `enqueue` значило бы завести второй путь пробы файла в обход
            // `MediaProbe`/`YouTubeAudioSource`.
            notifier?.noteFileDuration(duration)
            try Task.checkCancellation()

            apply(job.id) { TranscriptionQueueLogic.updatePreparingProgress($0, progress: 1) }
            apply(job.id) { TranscriptionQueueLogic.beginRunning($0) }
            queueStore.save(jobs)

            let detector = speakerDetection.flatMap { $0.shouldAnalyze(job.source) ? $0 : nil }
            let speechShare = detector == nil ? 1.0 : 0.8
            let transcribeTimer = PhaseTimer()
            let transcript = try await transcriber.transcribe(
                fileAt: url,
                language: job.language
            ) { [weak self] progress in
                Task { @MainActor in
                    self?.noteProgress(job.id, fraction: progress * speechShare)
                }
            }
            try Task.checkCancellation()

            logTiming(job, prepare: prepareElapsed, transcribe: transcribeTimer.elapsed,
                      total: jobTimer.elapsed, duration: duration)

            // Словарь и нормализация применяются до сохранения: то, что человек увидит на
            // экране расшифровки, в истории и в ответе агенту, — один и тот же исправленный
            // текст, а не три разных.
            var finalTranscript = corrected(transcript)
            if let detector {
                noteProgress(job.id, fraction: speechShare)
                finalTranscript = try await detector.process(
                    finalTranscript, url: url, recordingID: job.source.speakerRecordingID
                ) { [weak self] value in
                    Task { @MainActor [weak self] in
                        self?.noteProgress(job.id, fraction: speechShare + value * 0.18)
                    }
                }
                try Task.checkCancellation()
            }
            try save(finalTranscript, for: job, duration: duration)
            apply(job.id) { TranscriptionQueueLogic.finish($0) }
            completeChannel(job.id, with: .finished(finalTranscript))
        } catch is CancellationError {
            pausedForDictation = handleCancellation(of: job)
        } catch {
            let reason = describe(error)
            apply(job.id) { TranscriptionQueueLogic.fail($0, reason: reason) }
            completeChannel(job.id, with: .failed(reason))
        }

        // Терминальное состояние — успех, отмена или ошибка, одинаково (R31, AC28):
        // temp-файлы задачи больше не нужны. Пауза терминальным состоянием не является и
        // файлы сохраняет (REV-2): распознавание всё равно начнётся с нуля (чекпойнта в
        // середине у `AsrManager` нет), но скачивание — отдельная фаза, и её результат
        // переиспользуем. Иначе каждое нажатие хоткея во время загрузки длинного видео
        // отбрасывало бы скачанное, и при частой диктовке задача-ссылка не доехала бы.
        if !pausedForDictation {
            mediaStorage.cleanup(for: job.id)
        }

        queueStore.save(jobs)
        runningTask = nil
        runningJobID = nil
        stopReason = nil

        // Раннего выхода на паузе здесь быть не может: диктовка могла закончиться раньше,
        // чем отмена дошла до точки приостановки, — тогда `.resume` отработал вхолостую
        // (`runningTask` был ещё занят), и поднять задачу больше некому. Под диктовку это
        // ничего не запустит: `processNext()` сам сверяется с `appState` (см. `stopReason`).
        processNext()

        // `processNext()` уже подхватил бы следующую `.waiting`-задачу и переустановил
        // `runningTask`, если она была — `nil` здесь и значит «очередь опустела» (R29).
        if runningTask == nil {
            // Терминальность — одно определение на проект (`TranscriptionQueueLogic.isTerminal`),
            // общее с удалением строк: уведомитель считает успех, ошибку и отмену одинаково
            // (R29, см. doc-комментарий `CompletionNotifierLogic.shouldNotify`).
            let completedCount = jobs.filter { TranscriptionQueueLogic.isTerminal($0.state) }.count
            notifier?.queueDidBecomeIdle(completedCount: completedCount)
        }
    }

    private func logTiming(_ job: TranscriptionJob, prepare: Duration, transcribe: Duration,
                           total: Duration, duration: TimeInterval) {
        let timing = TranscriptionTimingLogic.summary(
            label: Self.timingLabel(for: job.source),
            phases: [.init("prepare", prepare), .init("transcribe", transcribe)],
            total: total,
            mediaDuration: duration,
            realtimePhase: "transcribe"
        )
        TranscriptionTimingLog.logger.info("\(timing, privacy: .public)")
    }

    /// Обрабатывает отмену `Task`, пойманную в `run(_:)`, — различает паузу ради диктовки и
    /// обычную отмену по `stopReason`, делает переход состояния и закрывает/извещает канал
    /// (Task 22). Возвращает `true`, если остановка была паузой: тогда временные файлы задачи
    /// в `run(_:)` не убираются (REV-2) — вынесено отдельной функцией, а не оставлено в теле
    /// `run(_:)`, только ради длины тела (`function_body_length`), логика не разрослась.
    /// Прогоняет распознанный текст через ту же постобработку, что и диктовка, — если она
    /// вообще передана (см. `TranscriptionQueue.postProcessor`).
    ///
    /// Сегменты правятся **по словам, а не по токенам**. Движок отдаёт подсловные куски —
    /// у «ресепшн» это «ре», «се», «п», «ш», «н», — и правило словаря не совпадёт ни с одним
    /// из них по отдельности: обработка каждого токена сама по себе была бы холостой во всех
    /// случаях, кроме односложных слов. Поэтому токены сначала склеиваются в слова тем же
    /// правилом, которым это делают субтитры (`WordTimingLogic.wordSpans`), правило словаря
    /// применяется к целому слову, и изменившееся слово возвращается в поток **одним** токеном
    /// с таймкодами всего диапазона.
    ///
    /// Так исправление доезжает и до субтитров: SRT/VTT собираются из этих же сегментов
    /// (`TranscriptExportLogic.cues`), и без этого экспорт показывал бы сырой вывод движка
    /// при исправленном тексте рядом.
    ///
    /// Слово, которое правило не тронуло, остаётся набором своих токенов как был — дробность
    /// таймкодов теряется только там, где текст и так изменился и посимвольные границы
    /// восстановить неоткуда.
    ///
    /// Известная граница: многословное правило («супер виспер» → «SuperWhisper») сработает
    /// в полном тексте и не сработает в сегментах — слова там разделены, а решать, какому из
    /// них достанется замена и куда деть таймкоды остальных, постобработчику нечем.
    private func corrected(_ transcript: Transcript) -> Transcript {
        guard let postProcessor else { return transcript }
        return Transcript(
            text: postProcessor.process(transcript.text),
            segments: Self.correctedSegments(transcript.segments, process: postProcessor.process)
        )
    }

    /// Чистая часть правки сегментов — `static`, чтобы её можно было проверить тестом без
    /// живой очереди с её хранилищами и таймерами.
    static func correctedSegments(_ tokens: [Segment], process: (String) -> String) -> [Segment] {
        var result: [Segment] = []
        var index = 0

        for span in WordTimingLogic.wordSpans(in: tokens) {
            while index < span.tokenRange.lowerBound {
                result.append(tokens[index])
                index += 1
            }

            let replacement = process(span.text)
            if replacement == span.text {
                result.append(contentsOf: tokens[span.tokenRange])
            } else {
                // Ведущий пробел первого токена — часть правила склейки: именно он открывает
                // следующее слово. Потеряв его, склейка слепила бы исправленное слово
                // с предыдущим.
                let leading = tokens[span.tokenRange.lowerBound].text.prefix { $0 == " " || $0 == "\n" || $0 == "\t" }
                result.append(Segment(
                    text: leading + replacement,
                    startTime: span.startTime,
                    endTime: span.endTime
                ))
            }
            index = span.tokenRange.upperBound
        }

        while index < tokens.count {
            result.append(tokens[index])
            index += 1
        }
        return result
    }

    private func handleCancellation(of job: TranscriptionJob) -> Bool {
        switch stopReason {
        case .dictation:
            // Остановила диктовка. `.waiting`, а не `.cancelled`: задача доедет сама после
            // неё (Task 27, R10, R32), её не отменяли. Канал не закрывается — только получает
            // нетерминальное «жди» (Task 22): для внешнего слушателя (MCP) это честная долгая
            // пауза, а не провал.
            apply(job.id) { Self.pauseForDictation($0) }
            notifyChannelWaitingForDictation(job.id)
            return true
        case .userCancelled, .none:
            // `.none` по построению недостижимо. Трактовка «отменил пользователь» выбрана
            // осознанно: задача остаётся видимой отменённой и её можно поставить заново, тогда
            // как обратная запускала бы работу вопреки намерению.
            apply(job.id) { TranscriptionQueueLogic.cancel($0) }
            completeChannel(job.id, with: .cancelled)
            return false
        }
    }

    /// Готовит звук для обеих фаз задачи (R9, R18) — у файла это повторная проверка того, что
    /// уже лежит на диске (`validate(_:)`), у ссылки это сетевое скачивание аудиодорожки через
    /// `youtubeAudioSource`. Обе ветки заканчивают фазу `.preparing`, единую для файла и ссылки
    /// (не вторая параллельная модель фаз, R22): визуальная различимость сетевого этапа —
    /// забота `TranscribeViewLogic.statusText(for:source:)`, а не этой функции.
    ///
    /// Для ссылки повторный `validate(_:)` после скачивания не нужен: `YouTubeKitAudioSource`
    /// уже проверяет скачанный файл через `MediaProbe` внутри `downloadAudio(from:jobID:)` — в
    /// отличие от файла, который мог измениться на диске за время ожидания в очереди.
    private func prepareAudio(for job: TranscriptionJob) async throws -> (url: URL, duration: TimeInterval) {
        switch job.source {
        case .file(let url):
            if SupportedMediaTypes.ffmpegExtensions.contains(url.pathExtension.lowercased()) {
                let directory = try mediaStorage.directory(for: job.id)
                let audio = try await FFmpegAudio.extract(from: url, in: directory)
                return (audio, try await validate(audio))
            }
            let duration = try await validate(url)
            return (url, duration)
        case .recording(_, _, let url):
            // Дорожка созвона — обычный файл на диске, только его записало само приложение
            // минуту назад. Проверка та же: файл мог не дописаться, если запись оборвалась.
            let duration = try await validate(url)
            return (url, duration)
        case .link(let url):
            guard let youtubeAudioSource else {
                throw TranscriptionQueueRunError.linkSourceNotSupportedYet
            }
            // Прогресс скачивания едет в ту же фазу `.preparing`, что и у файла: раньше полоса
            // стояла на нуле всё время загрузки, и раздел выглядел зависшим ровно там, где
            // работы больше всего.
            let download = try await youtubeAudioSource.downloadAudio(
                from: url,
                jobID: job.id
            ) { [weak self] fraction in
                // `guard let self` до `Task`, а не `self?.` внутри него: захват слабой
                // переменной вложенным конкурентным замыканием — гонка по самой ссылке,
                // а не только по состоянию (в Swift 6 это уже ошибка компиляции).
                guard let self else { return }
                Task { @MainActor in
                    // К моменту доставки прогресса задача уже может разделять голоса
                    // или даже завершиться. Не возвращаем её к подготовке.
                    guard self.runningJobID == job.id else { return }
                    self.apply(job.id) { current in
                        guard case .preparing(let value) = current.state, fraction > value else { return current }
                        return TranscriptionQueueLogic.updatePreparingProgress(current, progress: min(1, fraction))
                    }
                }
            }
            // Название приходит вместе с потоками и сразу становится подписью строки: до
            // этого момента строка подписана ссылкой, потому что больше нечем.
            if let title = download.title {
                apply(job.id) { job in
                    var named = job
                    named.title = title
                    return named
                }
                queueStore.save(jobs)
            }
            return (download.fileURL, download.duration)
        }
    }

    /// Дозагружает названия задачам-ссылкам, у которых их нет.
    ///
    /// Название появляется на фазе подготовки, вместе с потоками, — и только там. У задачи,
    /// которая эту фазу уже прошла (или прошла её версией приложения, где названий ещё не
    /// было), названия нет и взяться ему неоткуда: завершённая задача второй раз не
    /// выполняется. Строка так и оставалась подписана ссылкой навсегда — ровно то, что
    /// выглядит как «название не сохранилось», хотя сохранять было нечего.
    ///
    /// Зовётся при появлении раздела Transcribe, а не при запуске приложения: сеть здесь
    /// нужна ради подписи строки, которую человек прямо сейчас смотрит, — ходить за ней в
    /// фоне у того, кто раздел не открывает, не за чем.
    ///
    /// По одной ссылке за раз, а не пачкой параллельных запросов: строк единицы, спешить
    /// некуда, а десяток одновременных обращений к YouTube — верный способ получить отказ
    /// по частоте. Каждое найденное название сохраняется сразу: прерванный на середине
    /// проход оставляет уже дозагруженные названия на диске.
    func backfillMissingTitles() async {
        guard let youtubeAudioSource else { return }

        for job in jobs {
            guard case .link(let url) = job.source, job.title == nil else { continue }
            guard let title = await youtubeAudioSource.title(for: url),
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // Задача могла исчезнуть из очереди (удалили строку), пока шёл запрос: `apply`
            // по несуществующему id — no-op, и сохранять тогда нечего.
            guard jobs.contains(where: { $0.id == job.id }) else { continue }
            apply(job.id) { current in
                var named = current
                named.title = title
                return named
            }
            queueStore.save(jobs)
        }
    }

    private func validate(_ url: URL) async throws -> TimeInterval {
        switch await MediaProbe.probe(url: url) {
        case .supported(let duration, _):
            return duration
        case .noAudioTrack:
            throw TranscriptionQueueRunError.mediaRejected(Localized.text("The file has no audio track."))
        case .protectedContent:
            throw TranscriptionQueueRunError.mediaRejected(
                Localized.text("Protected content cannot be transcribed.")
            )
        case .unsupportedFormat:
            throw TranscriptionQueueRunError.mediaRejected(Localized.text("This file format is not supported."))
        case .damaged:
            throw TranscriptionQueueRunError.mediaRejected(Localized.text("The file appears to be damaged."))
        }
    }

    /// `duration` — единственное, что зависит от того, что фактически распозналось (файл на
    /// диске или скачанный `audio.m4a` во временном каталоге задачи); сам источник записи —
    /// всегда `job.source` (`storedSource(for:)`), а не путь скачанного файла, иначе ссылка
    /// сохранилась бы в хранилище как локальный временный файл и `TranscriptExportLogic.record`
    /// не нашёл бы её обратно по исходной ссылке.
    private func save(_ transcript: Transcript, for job: TranscriptionJob, duration: TimeInterval) throws {
        let record = FileTranscriptRecord(
            source: storedSource(for: job.source),
            duration: duration,
            language: LanguageCode.code(for: job.language),
            text: transcript.text,
            segments: transcript.segments.map(\.stored)
        )
        do {
            try transcriptStore.append(record)
        } catch {
            let reason = error.localizedDescription
            throw TranscriptionQueueRunError.storageFailed(
                Localized.text("Failed to save the transcript: \(reason)")
            )
        }
    }
}
