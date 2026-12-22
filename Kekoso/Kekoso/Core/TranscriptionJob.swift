//
//  TranscriptionJob.swift
//  Kekoso
//

import Foundation

/// Источник задачи очереди: локальный файл или ссылка YouTube (R1, R18).
///
/// Отдельный тип от `FileTranscriptSource` (`Infrastructure/FileTranscriptStore.swift`) —
/// намеренно, а не второй тип с той же семантикой без нужды: `FileTranscriptSource` хранит путь
/// **строкой** на момент уже готовой расшифровки (это осознанный выбор того типа — без
/// security-scoped bookmark'ов, см. его doc-комментарий), а `JobSource` описывает ещё не
/// начатую или выполняющуюся задачу, для которой нужен рабочий `URL`: им читают файл
/// (`MediaProbe`, `ASREngine`) и по нему же сравнивают задачи на дубль (R9). Совпадающий набор
/// кейсов — совпадение формы источника расшифровки, а не повод сводить два разных по времени
/// жизни типа в один.
nonisolated enum JobSource: Sendable, Equatable {
    case file(URL)
    case link(URL)

    /// Дорожка записи созвона. `id` — запись, которой она принадлежит, `track` — чья это
    /// сторона разговора, `url` — файл дорожки внутри папки записи.
    ///
    /// Отдельный кейс, а не `.file` с путём во внутреннюю папку, ровно по двум причинам, и обе
    /// видны человеку. Первая: в списке Transcribe задача-запись должна называться понятно
    /// («Call recording — Others»), а не показывать путь вида
    /// `…/Recordings/6C3E…/system.m4a`. Вторая: координатору записи нужно узнавать **свои**
    /// задачи среди чужих — по `id`, а не разбором пути, который однажды изменится.
    case recording(id: UUID, track: RecordingTrack, url: URL)

    /// Файл, из которого читается звук. Для записи созвона — дорожка; для ссылки — ничего,
    /// её ещё предстоит скачать.
    var fileURL: URL? {
        switch self {
        case .file(let url): return url
        case .recording(_, _, let url): return url
        case .link: return nil
        }
    }
}

/// Состояние задачи очереди — с прогрессом на фазах, где он есть, и причиной ошибки, где задача
/// завершилась неудачей.
///
/// Разные случаи разведены типами, а не общим `nil`/`Bool` (анти-паттерн проекта): `.preparing`
/// и `.running` несут разный смысл прогресса (R9 — загрузка/декодирование против распознавания),
/// а `.failed` несёт текст причины, который `.cancelled` (другой исход, по инициативе
/// пользователя) намеренно не несёт вовсе.
nonisolated enum JobState: Sendable, Equatable {
    case waiting
    /// Подготовка: скачивание ссылки или декодирование файла. `Double` — доля выполнения, 0...1.
    case preparing(Double)
    /// Распознавание речи. `Double` — доля выполнения, 0...1.
    case running(Double)
    case done
    case failed(String)
    case cancelled

    /// Идёт ли работа прямо сейчас — то есть занят ли движок распознавания или сеть.
    ///
    /// Нужен не самой очереди (она обходится приватным `runningTask`), а тем, кто обязан её
    /// не потревожить: библиотека моделей не даёт сменить или удалить модель, пока задача в
    /// работе, — тем же правилом, каким это уже запрещено во время записи.
    var isInProgress: Bool {
        switch self {
        case .preparing, .running: return true
        case .waiting, .done, .failed, .cancelled: return false
        }
    }
}

/// Одна задача очереди файлов и ссылок (R8, R9, R11).
///
/// `nonisolated`: чистый value-тип без побочных эффектов — им оперирует и `TranscriptionQueueLogic`
/// (чистые переходы ниже), и будущая `@MainActor`-очередь (Task 11), которая держит
/// `[TranscriptionJob]` как источник истины для UI; синхронная работа с ним из неглавной
/// изоляции без явного `nonisolated` потребовала бы `await` при дефолтной `MainActor`-изоляции
/// проекта.
nonisolated struct TranscriptionJob: Identifiable, Sendable, Equatable {
    let id: UUID
    let source: JobSource
    /// `nil` — язык не указан, распознаётся в режиме `Auto` (R12). `var`, а не `let`: выбор
    /// языка делается на строке уже стоящей в очереди задачи (Task 25), а не только при
    /// постановке — значение меняется, пока задача ждёт своей очереди (см.
    /// `TranscriptionQueueLogic.setLanguage`).
    var language: ASRLanguage?
    var state: JobState

    /// Название видео у задачи-ссылки. `nil`, пока YouTube о нём не рассказал: в момент
    /// постановки в очередь известна только ссылка, название приходит вместе с потоками на
    /// фазе подготовки. У файла всегда `nil` — его имя и так видно в пути.
    var title: String?

    init(
        id: UUID = UUID(),
        source: JobSource,
        language: ASRLanguage? = nil,
        state: JobState = .waiting,
        title: String? = nil
    ) {
        self.id = id
        self.source = source
        self.language = language
        self.state = state
        self.title = title
    }
}

/// Итог задачи очереди, который получает поставивший её вызывающий через канал завершения
/// (Task 22) — вместо опроса `@Published jobs`. Заведён ради MCP-инструмента `transcribe_file`:
/// он обязан дождаться результата и вернуть текст агенту, а поллинг с матчингом по источнику
/// был бы хрупким и гонял бы гонки с самой очередью.
///
/// `.waitingForDictation` — нетерминальный сигнал: диктовка вытесняет активную задачу в
/// `.waiting` (Task 27, R10, R32), и для стороннего слушателя это долгая пауза, а не провал —
/// канал остаётся открытым, задача доедет сама, и следом придёт терминальный случай.
///
/// `.duplicate` — явный отказ повторной постановке того же источника, чья исходная задача ещё
/// не завершилась (`TranscriptionQueueLogic.isDuplicate` считает дублем источник в любом
/// состоянии). Молчаливый `nil`, которым отвечает `enqueue` без канала, здесь недостаточен:
/// вызывающему с каналом нечем отличить дубль от исчезнувшей ссылки, если оба не отвечают.
nonisolated enum TranscriptionCompletion: Sendable, Equatable {
    case finished(Transcript)
    case failed(String)
    case cancelled
    case waitingForDictation
    case duplicate
}

/// Чистая логика очереди: выбор следующей задачи на исполнение, обнаружение дублей и переходы
/// `JobState` (R8, R9, R11).
///
/// Очередь строго последовательна не из простоты, а по двум фактам из research.md: Neural Engine
/// один, и у `AsrManager` одна progress-сессия на экземпляр — поэтому `nextJob` всегда отдаёт
/// не более одной задачи, и отменённые/упавшие/готовые задачи ею больше не выбираются.
///
/// `nonisolated`: чистые функции без побочных эффектов и без владения массивом задач — им
/// оперирует вызывающая `@MainActor`-очередь (Task 11).
nonisolated enum TranscriptionQueueLogic {
    /// Выбирает ровно одну задачу для исполнения — первую по порядку постановки со статусом
    /// `.waiting`. Отменённые, упавшие и уже завершённые задачи пропускаются и повторно не
    /// выбираются, порядок постановки при этом сохраняется: пропуск задачи не на первом месте
    /// не сдвигает следующую за ней задачу вперёд очереди.
    static func nextJob(in jobs: [TranscriptionJob]) -> TranscriptionJob? {
        jobs.first { $0.state == .waiting }
    }

    /// Проверяет, стоит ли в очереди задача с тем же источником — тем же файлом или той же
    /// ссылкой (R9, edge case «один и тот же файл поставлен в очередь дважды»). Учитывает
    /// задачи в любом состоянии — совпадение источника считается дублем независимо от того,
    /// ждёт исходная задача, обрабатывается или уже завершилась.
    static func isDuplicate(_ source: JobSource, among jobs: [TranscriptionJob]) -> Bool {
        jobs.contains { $0.source == source }
    }

    // MARK: - Удаление строк (R9)

    /// Терминальное ли состояние — работа по задаче кончилась, чем бы ни кончилась: успехом,
    /// ошибкой или отменой. Одно определение на весь проект: по нему и уведомитель считает
    /// завершённые задачи пакета (R29), и список решает, какую строку можно убрать.
    static func isTerminal(_ state: JobState) -> Bool {
        switch state {
        case .done, .failed, .cancelled: return true
        case .waiting, .preparing, .running: return false
        }
    }

    /// Убирает одну задачу из списка — только терминальную. Активную и ждущую задачу удаление
    /// не трогает: у них уже есть свой глагол («Cancel»), и молчаливое исчезновение строки
    /// из-под идущей работы скрыло бы от человека то, что работа продолжается.
    ///
    /// Расшифровку в истории удаление строки не трогает — очередь и история живут отдельно
    /// (`FileTranscriptStore`): строка очереди говорит о работе, запись истории — о результате,
    /// и убранная с глаз строка не повод терять готовый текст.
    static func removing(_ jobID: UUID, from jobs: [TranscriptionJob]) -> [TranscriptionJob] {
        jobs.filter { job in
            guard job.id == jobID else { return true }
            return !isTerminal(job.state)
        }
    }

    /// Убирает разом все завершённые строки — то, ради чего кнопка «Clear finished» и
    /// существует: чистить список по одной строке после пачки файлов — работа, которой человек
    /// не подписывался заниматься. Активные и ждущие задачи остаются на месте.
    static func removingFinished(from jobs: [TranscriptionJob]) -> [TranscriptionJob] {
        jobs.filter { !isTerminal($0.state) }
    }

    /// Сколько строк уберёт `removingFinished(from:)` — по нему список решает, показывать ли
    /// кнопку очистки вообще: кнопка, которая ничего не сделает, не показывается.
    static func finishedCount(in jobs: [TranscriptionJob]) -> Int {
        jobs.filter { isTerminal($0.state) }.count
    }

    // MARK: - Переходы состояния

    /// `.waiting` → `.preparing(0)`: очередь берёт задачу в работу.
    static func begin(_ job: TranscriptionJob) -> TranscriptionJob {
        transition(job, to: .preparing(0))
    }

    /// Обновляет прогресс фазы подготовки (скачивание ссылки, декодирование файла) без смены фазы.
    static func updatePreparingProgress(_ job: TranscriptionJob, progress: Double) -> TranscriptionJob {
        transition(job, to: .preparing(progress))
    }

    /// `.preparing` → `.running(0)`: подготовка завершена, начинается распознавание.
    static func beginRunning(_ job: TranscriptionJob) -> TranscriptionJob {
        transition(job, to: .running(0))
    }

    /// Обновляет прогресс распознавания без смены фазы.
    static func updateRunningProgress(_ job: TranscriptionJob, progress: Double) -> TranscriptionJob {
        transition(job, to: .running(progress))
    }

    /// Задача успешно завершена.
    static func finish(_ job: TranscriptionJob) -> TranscriptionJob {
        transition(job, to: .done)
    }

    /// Задача завершена ошибкой — с текстом причины.
    static func fail(_ job: TranscriptionJob, reason: String) -> TranscriptionJob {
        transition(job, to: .failed(reason))
    }

    /// Задача отменена пользователем — может произойти на любой активной фазе (R9, AC9).
    static func cancel(_ job: TranscriptionJob) -> TranscriptionJob {
        transition(job, to: .cancelled)
    }

    /// Меняет язык-подсказку задачи (R12, Task 25) — выбор делается на строке задачи, а не
    /// глобально на приложение (research.md Pitfall 7: `language`-hint фильтрует кандидатов по
    /// алфавиту, поэтому единственно безопасный дефолт — `Auto`, а не общий для всех файлов
    /// язык). Разрешено только пока задача `.waiting`: `run(_:)` очереди читает `job.language`
    /// один раз, в момент старта, — смена языка на уже идущей фазе не повлияла бы на
    /// распознавание, а тихо создала бы у человека неверное ожидание, что она подействовала.
    static func setLanguage(_ job: TranscriptionJob, to language: ASRLanguage?) -> TranscriptionJob {
        guard job.state == .waiting else { return job }
        var updated = job
        updated.language = language
        return updated
    }

    private static func transition(_ job: TranscriptionJob, to state: JobState) -> TranscriptionJob {
        var updated = job
        updated.state = state
        return updated
    }
}
