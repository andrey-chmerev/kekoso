//
//  TranscriptionQueue.swift
//  Kekoso
//

import AppKit
import Combine
import Foundation
import os

// MARK: - Очередь

/// Исполнитель очереди файлов и ссылок (R7, R8, R9, R11) — `@MainActor` наблюдаемый объект,
/// обрабатывающий задачи строго по одной через инжектированный `FileTranscribing`.
///
/// Строго последовательна не из простоты, а по двум фактам из research.md: Neural Engine один,
/// и у `AsrManager` одна progress-сессия на экземпляр — поэтому в любой момент активна
/// не более одной задачи (`runningTask`/`runningJobID`), а выбор следующей отдан чистой
/// `TranscriptionQueueLogic.nextJob` (Task 10).
///
/// Отмена — через хранимый `Task`-хендл и `cancel()`, без собственных булевых флагов:
/// `runningTask?.cancel()` останавливает и `MediaProbe.probe` (её `AVAsynchronousKeyValueLoading`
/// сам уважает отмену `Task`), и `transcriber.transcribe` (обязанность реализации по контракту
/// `FileTranscribing`, см. её doc-комментарий).
///
/// Ограничения на длину/размер/время обработки файла нет нигде в этом типе — ни таймаута
/// на задачу, ни отсечки по длительности: R7 обещает «limited by your patience and disk space»,
/// и константа `RTFx` из документации намеренно не используется даже для оценки (Pitfall 10) —
/// она не воспроизводится на реальном железе и соврала бы пользователю сильнее, чем её отсутствие.
///
/// Не привязана к жизненному циклу какого-либо окна — обычный объект, не `View`/`Scene`,
/// поэтому закрытие главного окна (AC11) не отменяет и не приостанавливает `runningTask`.
@MainActor
final class TranscriptionQueue: ObservableObject {
    /// Все задачи в порядке постановки. `private(set)` — снаружи очередь меняют только
    /// через `enqueue`/`cancel`, чтобы её инварианты (не более одной активной задачи) не
    /// могли быть нарушены прямой записью в массив.
    @Published private(set) var jobs: [TranscriptionJob] = []

    /// Занята ли очередь прямо сейчас — читают те, кто обязан её не потревожить (смена и
    /// удаление модели в библиотеке). Своего флага рядом с `runningTask` нет намеренно: состояние
    /// задач и есть единственный источник правды о том, что происходит (см. `runningTask`).
    var hasJobInProgress: Bool {
        jobs.contains { $0.state.isInProgress }
    }

    let transcriber: FileTranscribing
    let speakerDetection: SpeakerDetection?
    let transcriptStore: FileTranscriptStoring
    let queueStore: TranscriptionQueueStoring
    let mediaStorage: TemporaryMediaStoring

    /// Загрузчик аудиодорожки для задач-ссылок (R18, R19) — `nil` по умолчанию, тем же приёмом,
    /// что и остальные необязательные зависимости `AppEnvironment` (см. её doc-комментарий):
    /// очередь остаётся собираемой и тестируемой без `YouTubeKitAudioSource`, которого
    /// `KekosoTests` не линкует. Настоящую реализацию подключает Task 28; пока её нет, задача-
    /// ссылка без инжектированного загрузчика завершается `.linkSourceNotSupportedYet`.
    let youtubeAudioSource: YouTubeAudioSource?

    /// Уведомитель о завершении пакета (R29) — `nil` по умолчанию, тем же приёмом, что и
    /// `youtubeAudioSource`: очередь остаётся собираемой и тестируемой без реального
    /// `UNUserNotificationCenter`. Настоящую реализацию подключает Task 28.
    let notifier: CompletionNotifying?

    /// Состояние диктовки (Task 27, R10, R32) — `nil` по умолчанию, тем же приёмом, что и
    /// `youtubeAudioSource`/`notifier`: без него подписка в `init` не заводится, и очередь
    /// ведёт себя так, будто диктовки не существует.
    let appState: AppState?

    /// Подписка на `appState.$recordingState` — источник паузы/возобновления очереди
    /// (Task 27). Хранится, иначе Combine отменит её сразу же, как только вернётся из `init`.
    private var recordingStateSubscription: AnyCancellable?

    /// Токен подписки на выход из приложения (R31, AC28) — снимается в `deinit`, тем же
    /// приёмом, что и `WindowMiniaturizationReporter`.
    private var terminationObserver: NSObjectProtocol?

    /// Центр уведомлений, через который приходит сигнал о выходе из приложения. В приложении —
    /// всегда `.default`; параметром он сделан ради тестов, и не для удобства: тест выхода
    /// вынужден слать `willTerminateNotification` сам, а в общем центре это уведомление
    /// получают ВСЕ живые очереди прогона разом — каждая подметает своё временное хранилище,
    /// снося файлы соседних тестов, которые в этот момент проверяют совсем другое.
    private let notificationCenter: NotificationCenter

    /// Хендл текущей активной задачи. `nil`, когда очередь простаивает (пуста или все
    /// задачи в терминальном состоянии) — единственный признак «идёт обработка», собственных
    /// флагов вроде `isProcessing`/`isCancelled` рядом с ним нет.
    var runningTask: Task<Void, Never>?

    /// `id` задачи, которую ведёт `runningTask` — нужен `cancel(_:)`, чтобы отличить отмену
    /// активной задачи (останавливает `runningTask`) от отмены ожидающей (просто меняет статус).
    var runningJobID: UUID?

    /// Почему остановлена активная задача. Не конкурирующий флаг отмены — механизм остановки
    /// прежний и единственный, `Task.cancel()`; здесь фиксируется только намерение, и
    /// фиксируется в момент действия, а не восстанавливается потом.
    ///
    /// Раньше причину определял `catch is CancellationError`, читая `appState.recordingState`.
    /// Между `cancel()` и этим `catch` лежит граница `await`, состояние диктовки успевает
    /// смениться — и намерение определялось неверно (REV-1): короткая диктовка заканчивалась
    /// раньше, чем отмена доходила до точки приостановки, и приостановленная задача молча
    /// помечалась отменённой, выпадая из очереди навсегда. Обратный порядок давал зеркальный
    /// дефект — явную отмену принимали за паузу, и задача воскресала после диктовки.
    var stopReason: StopReason?

    /// Кто остановил активную задачу: пользователь через `cancel(_:)` (задача уходит в
    /// `.cancelled` насовсем) или пауза ради диктовки (`.waiting`, доедет сама — R10, R32).
    enum StopReason {
        case userCancelled
        case dictation
    }

    /// Каналы завершения, открытые постановкой через `enqueue(_:language:completion:)` — по
    /// `id` задачи, а не по источнику (Task 22): после паузы ради диктовки задача остаётся той
    /// же и обязана достучаться до того же канала, а не потерять его со сменой ключа.
    var completionChannels: [UUID: (TranscriptionCompletion) -> Void] = [:]

    /// Терминальный исход задачи, уже случившийся к этому моменту, — по `id` (Task 22). Даёт
    /// повторной постановке того же источника (`enqueue`) вернуть уже готовый результат вместо
    /// второго молчаливого `nil`; переживает закрытие исходного канала, который к этому моменту
    /// уже вызван и удалён из `completionChannels`.
    ///
    /// Ограничен по размеру (`completionResultsCapacity`), а не растёт безостановочно (REV-3):
    /// пополняется на **каждое** терминальное завершение любой задачи — файла, ссылки, автозахвата
    /// из наблюдаемой папки, — а не только той, за которой кто-то пришёл через канал (тот вариант
    /// был опробован и отклонён: `duplicateOfFinishedSourceReceivesCachedTranscript` требует
    /// отдавать кешированный результат дублю даже тогда, когда у исходной постановки канала не
    /// было вовсе — так работает, например, повторное перетаскивание уже распознанного файла).
    /// Значит без границы это ровно то неограниченно растущее хранилище полного текста
    /// расшифровки, о котором предупреждает находка, — то же самое лечение, что уже применено
    /// к `MCPCallJournal.capacity`: старейшие записи вытесняются по порядку постановки, а не по
    /// времени последнего обращения — довольным дублю интересны недавно законченные задачи, а
    /// не что-то, что вышло из очереди много часов назад.
    var completionResults: [UUID: TranscriptionCompletion] = [:]

    /// Порядок появления записей в `completionResults` — сам словарь не хранит порядок вставки,
    /// а вытеснению нужно знать, какая запись старейшая.
    ///
    /// Без `private` по той же причине, что `completionResults` выше: вытеснение живёт в
    /// `TranscriptionQueue+Completion.swift`, а Swift не пускает расширение из другого файла
    /// к приватным членам. Снаружи модуля это поле по-прежнему не видно.
    var completionResultOrder: [UUID] = []

    /// Потолок `completionResults` — see doc-комментарий свойства. Внедряемый (не статическая
    /// константа), тем же приёмом, что и `notificationCenter`: реальный лимит тестировать сотнями
    /// живых транскрипций дорого и медленно, а чистое поведение вытеснения — дёшево на маленьком
    /// значении.
    nonisolated static let defaultCompletionResultsCapacity = 200
    /// Постобработка распознанного текста — та же цепочка, что у диктовки
    /// (`AppEnvironment.makeTextPostProcessor()`): пробелы, затем словарь пользователя.
    ///
    /// Пока её здесь не было, словарь работал **только** в диктовке: файл и ссылка — и в
    /// разделе Transcribe, и через `transcribe_file`/`transcribe_url` — отдавали сырой вывод
    /// движка молча, вопреки обещанию `vocabulary_list` применять правила после распознавания.
    /// `nil` — прежнее поведение: очередь обязана работать и без словаря.
    ///
    /// `var`, потому что `AppEnvironment` строит цепочку методом экземпляра, а из середины
    /// собственного `init` звать методы `self` нельзя — окружение присваивает её сразу после
    /// сборки. Параметр `init` остаётся ради теста.
    var postProcessor: (any TextPostProcessing)?

    /// Язык, назначенный активной модели (`AppPreferences.language(forModel:)`), — значение по
    /// умолчанию для задач, поставленных без явного языка.
    ///
    /// Пока его здесь не было, настройка языка действовала **только** на диктовку: файл,
    /// ссылка и запись созвона уходили в очередь без языка, то есть в auto, — а подпись в
    /// настройках («Recognition languages are chosen per model») обещает обратное. Auto на
    /// коротких и шумных кусках ошибается языком целиком, и человек, назначивший модели русский,
    /// получал английскую транскрипцию своего же созвона.
    ///
    /// Умолчание, а не принуждение: явный язык задачи (пикер в разделе Transcribe, параметр
    /// `transcribe_file`/`transcribe_url`) сильнее и подставляться не мешает.
    ///
    /// `var` по той же причине, что и `postProcessor`: окружение присваивает её сразу после
    /// сборки, потому что из середины собственного `init` звать методы `self` нельзя.
    var defaultLanguage: () -> ASRLanguage? = { nil }

    /// Без `private` по той же причине, что `completionResultOrder`: потолок читает вытеснение
    /// из соседнего файла.
    let completionResultsCapacity: Int

    init(
        transcriber: FileTranscribing,
        speakerDetection: SpeakerDetection? = nil,
        transcriptStore: FileTranscriptStoring,
        queueStore: TranscriptionQueueStoring,
        mediaStorage: TemporaryMediaStoring,
        youtubeAudioSource: YouTubeAudioSource? = nil,
        notifier: CompletionNotifying? = nil,
        appState: AppState? = nil,
        notificationCenter: NotificationCenter = .default,
        postProcessor: (any TextPostProcessing)? = nil,
        completionResultsCapacity: Int = TranscriptionQueue.defaultCompletionResultsCapacity
    ) {
        self.transcriber = transcriber
        self.speakerDetection = speakerDetection
        self.transcriptStore = transcriptStore
        self.queueStore = queueStore
        self.mediaStorage = mediaStorage
        self.youtubeAudioSource = youtubeAudioSource
        self.notifier = notifier
        self.appState = appState
        self.notificationCenter = notificationCenter
        self.postProcessor = postProcessor
        self.completionResultsCapacity = completionResultsCapacity

        // Остатки от сеанса, прерванного аварийным завершением (R31, Pitfall 24): чьи они —
        // уже не известно, поэтому подметается всё хранилище целиком, один раз перед стартом.
        mediaStorage.cleanupAll()

        // Задача, застигнутая в активной фазе на диске, — значит, `Task`, который её вёл,
        // погиб вместе с процессом (обычный перезапуск завершает все `Task`, аварийный тем
        // более — см. OQ2 в research.md). Она не может «доехать» сама, поэтому возвращается
        // в `.waiting` и обрабатывается заново с нуля, а не остаётся висеть «выполняющейся»
        // вечно.
        let recovered = queueStore.load().map(Self.recoverIfInterrupted)
        jobs = recovered
        queueStore.save(recovered)
        processNext()

        observeAppTermination()
        if let appState {
            observeDictation(appState)
        }
    }

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    /// Подписка на выход из приложения (R31, AC28): temp-файлы активной задачи не должны
    /// пережить закрытие процесса. `queue: nil` — блок выполняется синхронно на потоке, на
    /// котором нотификация запощена (главный поток, тот же, что ведёт саму очередь); `.main`
    /// доставил бы её асинхронно на следующий цикл main-очереди, к которому `terminate(_:)`
    /// уже мог позвать `exit()`.
    private func observeAppTermination() {
        terminationObserver = notificationCenter.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.mediaStorage.cleanupAll()
        }
    }

    /// Подписка на состояние диктовки (Task 27, R10, R32) — `dropFirst()`: `init` уже сам
    /// вызвал `processNext()` для стартового значения выше, второй раз его слать незачем.
    private func observeDictation(_ appState: AppState) {
        recordingStateSubscription = appState.$recordingState
            .dropFirst()
            .sink { [weak self] state in
                self?.applyDictationAction(DictationLogic.queueAction(for: state))
            }
    }

    /// Единственное место, где очередь узнаёт о диктовке (Task 27) — реагирует на решение
    /// `DictationLogic.queueAction(for:)`, само не читает `RecordingState` больше нигде.
    private func applyDictationAction(_ action: DictationLogic.QueueDictationAction) {
        switch action {
        case .pauseActiveJob:
            // Пустая или только ждущая очередь — `runningTask` уже `nil`, `cancel()` не делает
            // ничего: то же самое действие для любого состояния очереди (Done).
            // Причина записывается до `cancel()` и только когда есть что останавливать —
            // иначе она осталась бы висеть на задаче, которую запустят следующей (REV-1).
            //
            // Уже записанную причину не перебиваем: если пользователь только что отменил
            // задачу и сразу начал диктовать, отмена сильнее. Обратное превращало бы явную
            // отмену в паузу, и остановленная работа возобновлялась бы после диктовки.
            if runningTask != nil, stopReason == nil { stopReason = .dictation }
            runningTask?.cancel()
        case .resume:
            // Не `processNext()`: `@Published` шлёт значение в `willSet`, раньше, чем сама
            // `appState.recordingState` в памяти станет `.idle` — прочитай её `processNext()`
            // здесь же, увидел бы предыдущее значение. `state` из колбэка выше уже `.idle`.
            startNextJob()
        }
    }

    // MARK: - Постановка и отмена

    /// Ставит новый источник в очередь. Дубль (тот же файл/ссылка уже в очереди в любом
    /// состоянии, см. `TranscriptionQueueLogic.isDuplicate`) не добавляется повторно —
    /// возвращает `nil`.
    ///
    /// `completion` — необязательный канал завершения (Task 22), `nil` по умолчанию: шесть
    /// прежних вызывающих его не передают и продолжают работать байт в байт как раньше. Кто
    /// передал канал, получает по нему ровно один терминальный `TranscriptionCompletion` —
    /// кроме дубля уже выполняющегося источника, где второй постановки не было и канал
    /// закрывается сразу `.duplicate` или уже готовым результатом (`duplicateCompletion(for:)`).
    @discardableResult
    func enqueue(
        _ source: JobSource,
        language: ASRLanguage? = nil,
        completion: ((TranscriptionCompletion) -> Void)? = nil
    ) -> TranscriptionJob? {
        guard !TranscriptionQueueLogic.isDuplicate(source, among: jobs) else {
            completion?(duplicateCompletion(for: source))
            return nil
        }

        // Язык задачи фиксируется на постановке, а не читается при исполнении: человек видит
        // его в строке задачи и может поменять до старта — значит и в модели он должен быть тем
        // же, что на экране, а не подставляться где-то в глубине.
        let job = TranscriptionJob(source: source, language: language ?? defaultLanguage())
        jobs.append(job)
        if let completion { completionChannels[job.id] = completion }
        queueStore.save(jobs)
        processNext()
        return job
    }

    /// Отменяет задачу по `id` — может произойти на любой фазе (R9, AC9). Ожидающая задача
    /// просто помечается отменённой; активная — останавливается через `runningTask?.cancel()`,
    /// а её собственный переход в `.cancelled` делает `run(_:)` по перехваченному
    /// `CancellationError`.
    func cancel(_ jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return }

        switch job.state {
        case .waiting:
            apply(jobID) { TranscriptionQueueLogic.cancel($0) }
            // Ждущая задача может держать temp-файлы: приостановленная ради диктовки уходит
            // в `.waiting`, сохраняя скачанную дорожку (REV-2). Отмена терминальна — файлы
            // обязаны уйти (R31); для ничего не писавшей задачи это no-op.
            mediaStorage.cleanup(for: jobID)
            queueStore.save(jobs)
            // `.preparing`/`.running` закрывают канал асинхронно в `run(_:)`, когда сама
            // отмена доедет до `catch`; ждущая задача отменяется синхронно прямо здесь —
            // канал обязан закрыться тем же путём, а не молчанием (Task 22).
            completeChannel(jobID, with: .cancelled)
        case .preparing, .running:
            guard runningJobID == jobID else { return }
            stopReason = .userCancelled
            runningTask?.cancel()
        case .done, .failed, .cancelled:
            break
        }
    }

    /// Убирает завершённую строку из списка по нажатию крестика. Активную задачу не трогает
    /// (`TranscriptionQueueLogic.removing` — см. её doc-комментарий про «Cancel» как отдельный
    /// глагол), поэтому проверять состояние здесь второй раз не нужно.
    ///
    /// `mediaStorage.cleanup(for:)` вызывается ещё раз, хотя терминальный переход уже прибрал
    /// временные файлы задачи: для прибранной задачи это no-op, а строка, уходящая из списка, —
    /// последний момент, когда о её файлах вообще кто-то помнит.
    func remove(_ jobID: UUID) {
        let remaining = TranscriptionQueueLogic.removing(jobID, from: jobs)
        guard remaining.count != jobs.count else { return }

        jobs = remaining
        mediaStorage.cleanup(for: jobID)
        queueStore.save(jobs)
        // Строка ушла из списка — `duplicateCompletion(for:)` больше не найдёт эту задачу по
        // источнику (её `jobs.first(where:)` тоже не сработает), так что и кешированный исход
        // для дубля больше не нужен (REV-3): без этой строки запись пережила бы саму задачу.
        completionResults.removeValue(forKey: jobID)
        completionResultOrder.removeAll { $0 == jobID }
    }

    /// Убирает разом все завершённые строки — успешные, упавшие и отменённые (кнопка
    /// «Clear finished»). Идущая и ждущие задачи остаются в очереди и продолжают работать.
    func removeFinished() {
        let removed = jobs.filter { TranscriptionQueueLogic.isTerminal($0.state) }
        guard !removed.isEmpty else { return }

        jobs = TranscriptionQueueLogic.removingFinished(from: jobs)
        for job in removed {
            mediaStorage.cleanup(for: job.id)
            // См. `remove(_:)` — тот же повод снять кеш дубля: задачи ушли из списка.
            completionResults.removeValue(forKey: job.id)
            completionResultOrder.removeAll { $0 == job.id }
        }
        queueStore.save(jobs)
    }

    /// Меняет язык-подсказку задачи, ещё стоящей в очереди (R12, Task 25) — то же ограничение
    /// «только пока `.waiting`», что и в `TranscriptionQueueLogic.setLanguage`, которая делает
    /// саму трансформацию и no-op на активной/терминальной фазе. Изменение сохраняется в
    /// `queueStore` тем же путём, что и остальные структурные изменения очереди — язык обязан
    /// пережить перезапуск вместе с остальным состоянием задачи.
    func setLanguage(_ language: ASRLanguage?, for jobID: UUID) {
        apply(jobID) { TranscriptionQueueLogic.setLanguage($0, to: language) }
        queueStore.save(jobs)
    }

    /// Применяет чистую трансформацию `TranscriptionQueueLogic` к текущему (не «застывшему»
    /// на момент захвата) состоянию задачи с данным `id` — прогресс мог обновиться между
    /// постановкой в очередь и этим вызовом.
    func apply(_ jobID: UUID, _ transform: (TranscriptionJob) -> TranscriptionJob) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index] = transform(jobs[index])
    }

    /// Возвращает задачу, прерванную ради диктовки, в `.waiting` — тем же приёмом, что
    /// `recoverIfInterrupted` для аварийного перезапуска (Task 27): пользователь её не отменял,
    /// поэтому `.cancelled` здесь неверно.
    static func pauseForDictation(_ job: TranscriptionJob) -> TranscriptionJob {
        var paused = job
        paused.state = .waiting
        return paused
    }

    private static func recoverIfInterrupted(_ job: TranscriptionJob) -> TranscriptionJob {
        switch job.state {
        case .preparing, .running:
            var recovered = job
            recovered.state = .waiting
            return recovered
        case .waiting, .done, .failed, .cancelled:
            return job
        }
    }
}

/// Вспомогательные преобразования очереди — в расширении, а не в теле класса: тело уже на
/// верхней границе базового долга swiftlint, а этим трём функциям состояние очереди не нужно
/// вовсе, только их аргументы. Расширение без `private`: исполнение задач живёт в
/// `TranscriptionQueue+Execution.swift`, а к приватному соседний файл Swift не пускает.
extension TranscriptionQueue {
    /// Метка задачи в замере: тип источника, но не сам путь и не ссылка — в системном логе
    /// имени чужого файла и адреса видео быть не должно.
    static func timingLabel(for source: JobSource) -> String {
        switch source {
        case .file: return "file"
        case .link: return "youtube"
        case .recording: return "call-recording"
        }
    }
    /// Источник задачи в форме, в которой его пишет хранилище — та же перекладка `URL` → строка,
    /// что и в `TranscriptExportLogic.storedSource(for:)` (`Shell/TranscriptExportLogic.swift`),
    /// продублированная здесь намеренно по той же причине, что объясняет её doc-комментарий:
    /// эта очередь не выставляет свою версию наружу, а отдельный протокол ради одной функции —
    /// усложнение не по задаче.
    func storedSource(for source: JobSource) -> FileTranscriptSource {
        switch source {
        case .file(let url): return .file(path: url.path)
        case .link(let url): return .link(url: url.absoluteString)
        // Дорожка записи хранится как файл — связь с записью держит `RecordingStore`.
        case .recording(_, _, let url): return .file(path: url.path)
        }
    }
    func describe(_ error: Error) -> String {
        if let runError = error as? TranscriptionQueueRunError {
            return runError.errorDescription ?? Localized.text("Transcription failed.")
        }
        if let transcribingError = error as? FileTranscribingError {
            return transcribingError.errorDescription ?? Localized.text("Transcription failed.")
        }
        if let youtubeError = error as? YouTubeAudioSourceError {
            return YouTubeFailureText.message(for: youtubeError)
        }
        return error.localizedDescription
    }
}
