//
//  TranscribeViewLogic.swift
//  Kekoso
//

import Foundation

// MARK: - Логика

/// Чистые решения раздела `Transcribe`: что делать с перетащенными или выбранными файлами —
/// какие уходят в очередь, а какие отклоняются и с каким текстом (R1, R2, R4) — и как состояние
/// задачи очереди читается строкой списка (R9: текст фазы и определённый прогресс).
///
/// Отклонение здесь — только быстрый UI-фильтр по расширению из `SupportedMediaTypes`, а не
/// полная проверка декодируемости (R5): та решается позже, попыткой открытия внутри очереди
/// (`TranscriptionQueue.validate`, Task 11) — расширение не лжёт настолько сильно, чтобы файл
/// заведомо чужого формата стоило пропускать до постановки в очередь.
///
/// `nonisolated`: чистые функции без побочных эффектов, тот же приём, что у `TranscriptionQueueLogic`.
nonisolated enum TranscribeViewLogic {
    /// Итог разбора пачки url при перетаскивании или выборе файлов: что реально уйдёт в
    /// очередь, и текст отказа для того, что не уйдёт (`nil`, если отказов не было).
    struct DropOutcome: Equatable {
        let accepted: [URL]
        let rejectionMessage: String?
    }

    /// Разбирает пачку url разом (R4 — несколько файлов за одно действие, AC1): каждый url
    /// проверяется по отдельности, принятые и отклонённые не мешают друг другу — часть пачки
    /// может уйти в очередь, пока для другой части показывается один общий текст отказа.
    static func evaluate(
        _ urls: [URL],
        supportedExtensions: [String] = SupportedMediaTypes.extensions
    ) -> DropOutcome {
        var accepted: [URL] = []
        var rejected: [URL] = []
        for url in urls {
            if isSupported(url, extensions: supportedExtensions) {
                accepted.append(url)
            } else {
                rejected.append(url)
            }
        }
        let message = rejected.isEmpty
            ? nil
            : rejectionMessage(for: rejected, supportedExtensions: supportedExtensions)
        return DropOutcome(accepted: accepted, rejectionMessage: message)
    }

    /// Поддерживается ли расширение файла — регистронезависимо: Finder и drag source отдают
    /// расширение в исходном регистре имени файла, `.MP3` и `.mp3` при этом один и тот же формат.
    static func isSupported(_ url: URL, extensions: [String] = SupportedMediaTypes.extensions) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// Текст отказа (AC5): называет и что отклонено, и что открыть можно — «формат не
    /// поддерживается» без списка форматов оставляет человека гадать, что делать дальше.
    static func rejectionMessage(
        for rejected: [URL],
        supportedExtensions: [String] = SupportedMediaTypes.extensions
    ) -> String {
        let formats = supportedExtensions.joined(separator: ", ")
        guard let first = rejected.first else { return "" }
        if rejected.count == 1 {
            return Localized.text(
                "“\(first.lastPathComponent)” is not a supported format. Kekoso opens: \(formats)."
            )
        }
        let names = rejected.map(\.lastPathComponent).joined(separator: ", ")
        return Localized.text("""
            \(rejected.count) files are not a supported format (\(names)). Kekoso opens: \(formats).
            """)
    }

    // MARK: - Порядок показа

    /// Порядок строк на экране — обратный порядку постановки: свежая задача сверху, старые
    /// уходят вниз. Человек кидает файл и видит его сразу, а не мотает список до конца, где
    /// он дописался бы в хвост.
    ///
    /// Порядок **показа**, а не порядок работы: сам массив очереди остаётся в порядке
    /// постановки, потому что по нему решается, кого распознавать следующим
    /// (`TranscriptionQueueLogic.nextJob` — первая `.waiting`). Разворачивать хранимый массив
    /// значило бы поменять очерёдность исполнения: последний брошенный файл лез бы вперёд
    /// тех, что ждут дольше него.
    static func displayOrder(_ jobs: [TranscriptionJob]) -> [TranscriptionJob] {
        jobs.reversed()
    }

    // MARK: - Строка очереди

    /// Заголовок строки — имя файла или сама ссылка, то, что человек узнаёт с первого взгляда.
    static func displayName(for source: JobSource) -> String {
        switch source {
        case .file(let url): return url.lastPathComponent
        case .link(let url): return url.absoluteString
        // Не путь во внутреннюю папку: `…/Recordings/6C3E…/system.m4a` человеку ничего не
        // говорит, а сторона разговора — говорит.
        case .recording(_, let track, _): return Localized.text("Call recording — \(track.speakerLabel)")
        }
    }

    /// Подпись строки очереди: у файла — имя файла, у ссылки — название видео, если YouTube
    /// его уже отдал (`YouTubeStreamLogic.title`). Пока название неизвестно — сама ссылка:
    /// строку надо чем-то опознавать с первой секунды, а не с конца подготовки.
    static func displayName(for job: TranscriptionJob) -> String {
        switch job.source {
        case .file(let url): return url.lastPathComponent
        case .link(let url): return YouTubeStreamLogic.title(job.title, fallbackLink: url)
        case .recording: return displayName(for: job.source)
        }
    }

    /// Есть ли у строки ссылка, которую можно скопировать. Только у задачи-ссылки: у файла
    /// копировать нечего — путь и так виден, а кнопка «скопировать» рядом с ним обещала бы
    /// действие, которого человек не просил.
    static func copyableLink(for source: JobSource) -> URL? {
        switch source {
        case .file, .recording: return nil
        case .link(let url): return url
        }
    }

    /// Символ типа источника — то, что читается в строке раньше имени: звук, видео или ссылка.
    /// Видео отличается от звука по расширению, потому что для человека это разные вещи, даже
    /// если очередь обходится с ними одинаково (из видео берётся аудиодорожка).
    ///
    /// Символы канонические из SF Symbols, а не свои: HIG просит брать системные для
    /// стандартных смыслов, и они автоматически получают вес и оптический размер текста рядом.
    static func sourceSymbol(for source: JobSource) -> String {
        switch source {
        case .link: return "link"
        // Запись созвона узнаётся по своему символу: в списке рядом с файлами и ссылками она
        // должна читаться как другой род задачи, а не как ещё один звуковой файл.
        case .recording: return "phone.badge.waveform"
        case .file(let url):
            return videoExtensions.contains(url.pathExtension.lowercased()) ? "film" : "waveform"
        }
    }

    /// Расширения, которые в строке показываются как видео. Список короткий намеренно: это
    /// подпись для глаза, а не проверка формата — годность файла решает `MediaProbe`, а
    /// поддерживаемость — `SupportedMediaTypes`.
    static let videoExtensions: Set<String> = [
        "mp4", "mov", "qt", "m4v", "mpg", "mpeg", "webm", "mkv", "avi", "ogv"
    ]

    /// Символ состояния рядом с его текстом — чтобы исход строки читался и без чтения слова.
    /// `nil` на активных фазах: там состояние уже показывает движущаяся полоса, второй знак
    /// рядом с ней был бы шумом.
    ///
    /// Символ всегда идёт **вместе** с текстом, а не вместо него: смысл не должен держаться
    /// на одном значке и его цвете (HIG, доступность).
    static func stateSymbol(for state: JobState) -> String? {
        switch state {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "slash.circle"
        case .waiting, .preparing, .running: return nil
        }
    }

    /// Причина отказа — отдельной строкой под именем файла, а не в узком поле статуса справа.
    /// Тексты причин длинные («This file format is not supported.»), и в статусе они рвались
    /// многоточием ровно там, где начиналось полезное. `nil` — у всех остальных состояний.
    static func failureReason(for state: JobState) -> String? {
        guard case .failed(let reason) = state else { return nil }
        return reason
    }

    /// Текст состояния строки. `.failed` здесь — короткое «Failed»: сама причина живёт
    /// отдельной строкой (`failureReason(for:)`), потому что в поле статуса ей не хватает
    /// ширины.
    static func statusText(for state: JobState) -> String {
        switch state {
        case .waiting: return Localized.text("Waiting")
        case .preparing: return Localized.text("Preparing")
        case .running: return Localized.text("Transcribing")
        case .done: return Localized.text("Done")
        case .failed: return Localized.text("Failed")
        case .cancelled: return Localized.text("Cancelled")
        }
    }

    /// Текст состояния строки для конкретного источника (R22, AC19): у ссылки фаза
    /// `.preparing` — это сетевое скачивание аудиодорожки, а не декодирование уже лежащего на
    /// диске файла, поэтому текст называет её отдельно («Downloading»), а не переиспользует
    /// нейтральное «Preparing» файлового пути — единственный сетевой вызов продукта обязан
    /// читаться как сетевой (research.md, продуктовая грабля про поле ссылки). Остальные
    /// состояния источник не различает — реюзает `statusText(for:)`, а не дублирует её `switch`.
    static func statusText(for state: JobState, source: JobSource) -> String {
        if case .preparing = state, case .link = source {
            return Localized.text("Downloading")
        }
        return statusText(for: state)
    }

    /// Определённый прогресс строки, `0...1` — единая шкала на обе фазы (R9): подготовка
    /// занимает первую половину, распознавание вторую, поэтому переход между ними не выглядит
    /// скачком назад. `nil` — прогресс не показывается вовсе: задача ещё не началась
    /// (`.waiting`) или уже в терминальном состоянии, где полоса не несёт смысла.
    ///
    /// `.done` — тоже терминальное состояние и тоже `nil`: полная полоса под словом «Done»
    /// ничего не добавляет к самому слову, а по её заливке продолжает идти живой блик
    /// (`GradientProgressBar`), и строка выглядит работающей, когда работа уже кончилась.
    static func progressFraction(for state: JobState) -> Double? {
        switch state {
        case .waiting: return nil
        case .preparing(let fraction): return fraction * 0.5
        case .running(let fraction): return 0.5 + fraction * 0.5
        case .done, .failed, .cancelled: return nil
        }
    }

    /// Можно ли отменить задачу в этом состоянии (R9, AC9) — на любой активной фазе, но не
    /// в терминальном состоянии.
    static func isCancellable(_ state: JobState) -> Bool {
        switch state {
        case .waiting, .preparing, .running: return true
        case .done, .failed, .cancelled: return false
        }
    }

    /// Можно ли убрать строку из списка — только завершённую, чем бы она ни завершилась.
    /// Зеркало `isCancellable`: у идущей задачи есть «Cancel», у завершённой — крестик, и
    /// никогда обе кнопки сразу. Само правило живёт в `TranscriptionQueueLogic.isTerminal` —
    /// удаление там и здесь обязано понимать «завершено» одинаково.
    static func isRemovable(_ state: JobState) -> Bool {
        TranscriptionQueueLogic.isTerminal(state)
    }

    /// Можно ли выгрузить расшифровку строки (R15) — только у завершённой задачи: до
    /// `.done` расшифровки ещё нет, а `.failed`/`.cancelled` её и не дадут никогда.
    static func isExportable(_ state: JobState) -> Bool {
        state == .done
    }

    // MARK: - Выбор языка на файл (R12, Task 25)

    /// Можно ли менять язык строки задачи (R12) — только пока задача `.waiting`: смена языка
    /// на уже идущей фазе не подействовала бы на распознавание (см. doc-комментарий
    /// `TranscriptionQueueLogic.setLanguage`), поэтому пикер её и не предлагает — не «есть, но
    /// без эффекта», а нет вовсе, тот же принцип видимости, что у `linkField`
    /// (`YouTubeAvailability.isEnabled`).
    static func isLanguageEditable(_ state: JobState) -> Bool {
        state == .waiting
    }

    // MARK: - Поле ссылки (R18, R22)

    /// Итог отправки текста, вставленного в поле ссылки (AC18, AC20): либо готовый `URL` для
    /// постановки в очередь, либо текст отказа для показа под полем.
    enum LinkSubmission: Equatable {
        case accepted(URL)
        case rejected(String)
    }

    /// Разбирает текст поля ссылки. Разбор — только через `YouTubeLinkLogic.parse`
    /// (единственное место разбора ссылок в проекте, см. её doc-комментарий) — здесь не
    /// заводится вторая копия regexp. `.video` — единственный успешный исход; у остальных трёх
    /// (`playlistWithoutVideo`, `notYouTubeLink`, `unrecognized`) уже есть различимый `message`
    /// (Done задачи 21) — он просто прокидывается дальше, не переизобретается заново.
    static func linkSubmission(for input: String) -> LinkSubmission {
        let outcome = YouTubeLinkLogic.parse(input)
        guard case .video = outcome else {
            return .rejected(outcome.message ?? Localized.text("Paste a link to a YouTube video"))
        }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            return .rejected(Localized.text("Paste a link to a YouTube video"))
        }
        return .accepted(url)
    }

    // MARK: - Модель распознавания (Task 28, AC12)

    /// Есть ли чем распознавать очередь — то есть установлена ли хоть одна модель.
    ///
    /// Раньше здесь проверялась ровно одна модель, `ModelCatalogue.defaultModel`: очередь файлов
    /// умела только Parakeet, чем бы человек ни пользовался в диктовке. С 2026-08-29 очередь
    /// работает на активной модели (`ActiveModelFileTranscriber`), и вопрос стал тем же, что у
    /// библиотеки: есть ли вообще на чём распознавать. Оставить прежнюю проверку значило бы
    /// показывать «модель не установлена» человеку, у которого установлен один Whisper и всё
    /// прекрасно работает.
    static func isTranscriptionModelInstalled(_ installed: [ModelDescriptor]) -> Bool {
        !installed.isEmpty
    }

    /// Текст предложения установить модель (AC12): раздел не должен молчать или показывать
    /// пустой экран, пока модели нет, — то же требование, что уже выполняет `ModelsLibraryLogic`
    /// для своего раздела, здесь текст свой, потому что причина другая (нельзя распознавать
    /// файлы, а не «библиотека моделей пуста»).
    static var modelMissingTitle: String { Localized.text("No speech model installed") }
    static var modelMissingExplanation: String {
        Localized.text("""
            Files and links are transcribed with the model you picked as active — the same one \
            dictation uses. Install a model in Models library, then come back here to queue \
            files and links.
            """)
    }
}
