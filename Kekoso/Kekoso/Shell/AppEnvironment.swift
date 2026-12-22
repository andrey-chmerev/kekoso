//
//  AppEnvironment.swift
//  Kekoso
//

import AppKit
import Combine
import Foundation
import os

/// Сборка приложения: единственное место, где конкретные реализации подсистем встречаются
/// друг с другом.
///
/// Заведена потому, что без неё построенные слои остаются набором несвязанных типов: конвейер
/// диктовки принимает всё через протоколы (и правильно делает — иначе он не тестировался бы),
/// но кто-то обязан один раз собрать настоящие реализации и передать их внутрь. Раньше эту
/// роль играли плейсхолдеры в сценах, и приложение собиралось, но не работало.
///
/// Запускаемся и до завершения онбординга, когда ещё нет модели и разрешений.
@MainActor
final class AppEnvironment: ObservableObject {
    /// Без `private`: `setShortcutRecording` в `AppEnvironment+Shortcuts.swift` логирует срабатывание
    /// страховочного таймера через этот же логгер, а не заводит себе второй, — тот же случай,
    /// что `EventTapHotkeyMonitor.logger`, читаемый из `+Watchdog.swift`.
    let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "environment")

    let appState: AppState
    let preferences: AppPreferences
    let modelStore: ModelStore?
    let history: TranscriptStoring?

    /// Автозапуск при входе в систему — за протоколом (`LoginItemControlling`), как апдейтер
    /// и разрешения: раздел настроек не должен знать про `SMAppService`.
    let loginItem: LoginItemControlling = LoginItemService()

    /// Звук границ записи — один экземпляр на приложение: он держит проигрываемый `NSSound`,
    /// чтобы тот не обрывался на середине, и читает настройки на каждый звук (см.
    /// `SystemSoundEffectPlayer`).
    let sounds = CallAwareSoundEffectPlayer(wrapped: SystemSoundEffectPlayer())

    /// Все три хранилища истории, взятые как уборщики (`HistoryPruning`): срок хранения меняется
    /// один раз, а удалять надо в трёх местах сразу — диктовка, расшифровки файлов, записи
    /// созвонов. Записи созвонов попали сюда из `assembleCallRecording()`, где добавлялись
    /// раньше: срок хранения не должен зависеть от того, собрался ли конвейер записи (без
    /// очереди распознавания он не собирается, а папка со старыми записями на диске остаётся). Без `private` — сама уборка живёт
    /// в `AppEnvironment+History.swift` (тот же приём, что у `logger`).
    var historyPruners: [any HistoryPruning] = []

    /// Хранилище готовых расшифровок файлов и ссылок (R15, R17, Task 28) — тем же приёмом
    /// мягкого отсутствия, что `history` выше: без доступного Application Support раздел
    /// Transcribe остаётся без выгрузки/копирования сохранённых расшифровок, но запуск не рвётся.
    let fileTranscriptStore: FileTranscriptStoring?

    /// Хранилище записей созвонов — тем же приёмом мягкого отсутствия, что `fileTranscriptStore`
    /// выше, и под тем же флагом `isSyntheticRun`.
    ///
    /// Собирается здесь, в `init`, а не внутри `assembleCallRecording()`, где создавалось
    /// раньше: тот вызывается **после** `assembleMCP()`, и чтение записей агентом
    /// (`MCPHistoryTools`) не собралось бы вовсе — обработчик получил бы `nil` и отвечал бы
    /// «хранилище недоступно» на живой машине с полным разделом Recordings. Конкретный тип, а не
    /// `any RecordingStoring`: тот же экземпляр уходит в уборку по сроку хранения, а `HistoryPruning`
    /// протоколом записи не описан (см. `historyPruners`).
    let recordingStore: RecordingStore?

    /// Единственная на приложение очередь распознавания файлов и ссылок (R1, R7-R11, R18, R29)
    /// — собрана здесь из настоящих реализаций (`FluidAudioFileTranscriber`,
    /// `YouTubeKitAudioSource`, `TemporaryMediaStorage`, `TranscriptionQueueStore`,
    /// `CompletionNotifier`); сама очередь принимает их только за протоколами, см. её
    /// doc-комментарий. `nil`, если `fileTranscriptStore` или `TranscriptionQueueStore` не
    /// собрались (Application Support недоступен) — тот же приём мягкого отсутствия: раздел
    /// Transcribe остаётся собираемым и показывает объяснение (AC12: предложение поставить
    /// модель), а не роняет запуск.
    let transcriptionQueue: TranscriptionQueue?

    /// Хранилище пользовательского словаря (R26) — тем же приёмом мягкого отсутствия, что
    /// `fileTranscriptStore` выше, и под тем же флагом `isSyntheticRun`, но по дополнительной
    /// причине: словарь здесь не только создаётся, а ещё и **читается** при сборке окружения,
    /// а через экран потом и переписывается. Без флага тест-хост и канва превью работали бы с
    /// настоящим `vocabulary.json` разработчика, и `AppEnvironmentTests` зависел бы от того,
    /// что в нём лежит. `nil` (недоступный Application Support) означает ровно одно: замен не
    /// будет — диктовка при этом работает, а приложение запускается (R28, AC20).
    ///
    let vocabularyStore: VocabularyStoring?

    /// Контур MCP. Собирается в `AppEnvironment+MCP.swift`, оттуда же присваивается — отсюда
    /// отсутствие `private`, как у `hotkey` и `folderWatcher`. Диспетчер собирается всегда
    /// (он не трогает ни диск, ни сеть), сокет — только в живом запуске (см. `isSyntheticRun`).
    let mcpCallJournal = MCPCallJournal()
    var mcpToolService: MCPToolService?
    var mcpConfirmationQueue: MCPConfirmationQueue?
    var mcpSocketServer: MCPSocketServer?
    let mcpSocketDirectory: URL?

    /// Постобработчик словаря — один на всё время жизни приложения, а не на координатор.
    ///
    /// Долгоживущий намеренно: координатор пересобирается при смене модели
    /// (`switchModel(to:)`), и словарь, привязанный к координатору, молча терялся бы вместе с
    /// прежним конвейером. Здесь же смена словаря — подмена снимка внутри одного и того же
    /// объекта (`reloadVocabulary()`), которую видит и уже собранный координатор.
    /// Без `private` по той же причине, что и `hotkey`: словарь и цепочка постобработки
    /// живут в `AppEnvironment+Vocabulary.swift`.
    let vocabularyPostProcessor = VocabularyPostProcessor()

    /// Контур перевода (R10, R14, R18, R23) — собран в `AppEnvironment+Translation.swift` тем же
    /// приёмом мягкого отсутствия, что `updates`: без ключа и без сети переводчика нет, а
    /// приложение работает дальше (AC18).
    let dictationModes: DictationModes
    let translation: TranslationServices

    /// Файлы из «Открыть с помощью» / Services (R1, AC4), ещё не поставленные в очередь.
    /// `AppDelegate.application(_:open:)` не может сам открыть окно и дотянуться до
    /// `TranscriptionQueue` — ни `openWindow`, ни настоящая очередь ему не видны, тем же
    /// ограничением, что описано у `MenuBarLabelView` для маршрутизации первого запуска, —
    /// поэтому он публикует url сюда, а окно уже само решает, что делать. Очищается
    /// (`clearPendingFileURLs()`) сразу после того, как `TranscribeView` их принял, чтобы то же
    /// значение не подхватилось повторно, если экран Transcribe будет открыт заново.
    @Published var pendingIntegration: IntegrationSetup?
    @Published var pendingFileURLs: [URL] = []

    /// Единственный на приложение захват звука. Отдаётся наружу намеренно: экран проверки
    /// микрофона в онбординге обязан слушать **тот же** захват, что и конвейер диктовки, —
    /// две сессии на одно устройство дерутся между собой.
    ///
    /// Тип — протокол, а не `MicrophoneCapture`, ради подмены в тестах: методы вокруг захвата
    /// здесь тонкие прокси, и без подмены проверить их нечем — сравнение прокси с самим
    /// вызовом даёт тавтологию, зелёную при любой реализации (REV-40).
    let capture: AudioCapture
    /// Без `private`: смена модели живёт в `AppEnvironment+ModelSwitch.swift` — та же
    /// причина, по которой не приватны `hotkey` и `folderWatcher`.
    let delivery = ClipboardPasteDelivery()
    /// Без `private`: кнопки панели подключаются в `AppEnvironment+Recording.swift`, а Swift
    /// не пускает расширение из другого файла к приватным членам — тот же случай, что `hotkey`
    /// и `folderWatcher`. Наружу модуля не выходит.
    let panel: RecordingPanel
    lazy var callRecordingMascot = CallRecordingMascot(preferences: preferences)

    /// Доставка сообщений диктовки в Notification Center — для видов окна, где показать текст
    /// негде (R6). `nil` в синтетическом прогоне: живая подсистема с системными уведомлениями
    /// в тестах и на канве превью не поднимается (DEC-012).
    ///
    /// Без `private`: `assembleMCP()` в `AppEnvironment+MCP.swift` передаёт её как
    /// `vocabularyChangeNotice` в `MCPLibraryTools`, а Swift не пускает расширение из другого
    /// файла к приватным членам — тот же случай, что `panel`/`hotkey` выше. Наружу модуля не
    /// выходит.
    let recordingNotices: (any RecordingNoticeDelivering)?
    /// Без `private`: `reconfigureHotkey()` живёт в `AppEnvironment+Shortcuts.swift`, а Swift
    /// не пускает расширение из другого файла к приватным членам. Наружу модуля не выходит.
    let hotkey: EventTapHotkeyMonitor
    private let secureInput = SecureInputMonitor()

    /// Страховка REV-15: `setShortcutRecording(true)` заводит этот таймер и держит его, пока не
    /// придёт `setShortcutRecording(false)`. Без `private` по той же причине, что `hotkey` выше
    /// — сам таймер заводится и снимается в `AppEnvironment+Shortcuts.swift`, а расширение из
    /// другого файла не видит `private`-члены. Наружу модуля не выходит.
    var shortcutRecordingSafetyTimer: Timer?

    /// Апдейтер (R8) — наружу отдаётся протоколом, а не типом Sparkle: сцены не должны знать,
    /// чем именно проверяются обновления. Опционален по тому же правилу мягкого отсутствия,
    /// что `modelStore` и `history`: не поднялся — приложение работает дальше без него, а
    /// пункт меню и переключатель в Конфигурации просто задизейблены.
    let updates: UpdateChecking?

    /// `private(set)`: смена модели живёт в `AppEnvironment+ModelSwitch.swift`, но запись в
    /// обход инвариантов смены (порядок unload → prepare → install) обязана идти только через
    /// `installCoordinator(_:)` ниже — иначе любой файл модуля мог бы подменить координатор,
    /// минуя `switchModel(to:)`/`activateDictation()` (REV-13).
    private(set) var coordinator: DictationCoordinator?

    /// Конвейер записи созвонов. `nil` — он не поднялся (нет хранилища записей, нет очереди
    /// распознавания): правило мягкого отсутствия действует и здесь, приложение обязано
    /// запускаться без него.
    var callRecording: CallRecordingCoordinator?
    /// Полностью приватен: расширению не нужен сырой доступ на чтение — только выгрузить
    /// прежний движок и поставить новый, а это делают `unloadCurrentEngine()`/`installEngine(_:)`
    /// ниже (REV-13).
    private var engine: ASREngine?

    /// Узкий шов для `AppEnvironment+ModelSwitch.swift`: выгружает активный движок и снимает
    /// его — единственный способ обнулить `engine` извне этого файла, чтобы отказ `prepare()`
    /// у нового движка не мог случайно оставить старый висеть невыгруженным.
    func unloadCurrentEngine() async {
        await engine?.unload()
        engine = nil
    }

    /// Движок под защитой от выдуманного на тишине — то, что получает приложение по умолчанию.
    ///
    /// Модель дописывает текст на паузах, и это свойство распознавания вообще, а не какой-то
    /// одной модели (`HallucinatedSegmentLogic`). Композиция собирается здесь, как
    /// `CompositeTextPostProcessor` и `CompositeModelStore` рядом: `ASREngineFactory` продолжает
    /// отвечать за один вопрос — какой движок какому семейству моделей.
    ///
    /// Тесты подставляют свою фабрику и получают движок без обёртки — им она только мешала бы
    /// увидеть, какой движок выбран.
    private static func guardedEngine(_ model: ModelDescriptor, _ storage: ModelStorage) -> ASREngine {
        SilenceGuardedASREngine(ASREngineFactory.make(for: model, storage: storage))
    }

    /// Узкий шов для `AppEnvironment+ModelSwitch.swift`: ставит уже подготовленный движок —
    /// единственный способ присвоить `engine` извне этого файла (см. её doc-комментарий выше).
    func installEngine(_ newEngine: ASREngine?) {
        engine = newEngine
    }

    /// Узкий шов для `AppEnvironment+ModelSwitch.swift`: подменяет координатор, когда его ещё
    /// не было (первое переключение модели до первой диктовки) — единственный способ записать
    /// в `coordinator` извне этого файла (см. её doc-комментарий выше).
    func installCoordinator(_ newCoordinator: DictationCoordinator?) {
        coordinator = newCoordinator
    }

    /// Запущены ли мы внутри тестового прогона.
    ///
    /// Правило одно на всё приложение: **живая подсистема, у которой есть расписание, сеть
    /// или уборка диска, в тестовом прогоне не поднимается**. `AppEnvironment` собирается за
    /// прогон десяток раз, и каждая такая подсистема заводилась бы поверх предыдущей.
    ///
    /// Под правило подпадают три вещи. Апдейтер: `SPUStandardUpdaterController(startingUpdater:
    /// true, …)` при создании заводит расписание фоновых проверок и ходит в сеть (R8).
    /// Очередь файлов: её `init` подметает общий каталог временных медиа и тут же берётся
    /// обрабатывать сохранённые на диске задачи — настоящим распознаванием и настоящим
    /// скачиванием, по данным разработчика, а не фикстуры. Наблюдатель за папкой: садится на
    /// реальный путь из настроек и живёт своей очередью.
    ///
    /// Тесты вместо этого идут ветками «подсистемы нет» — теми самыми, которые приложение
    /// обязано переживать по правилу мягкого отсутствия. Сами подсистемы проверяются
    /// собственными сьютами, где им отдают временный каталог.
    ///
    /// Канва превью Xcode подпадает под то же правило и по той же причине: она пересобирает
    /// вью (а с ней и `AppEnvironment`) на каждое нажатие клавиши в редакторе. Отдельного
    /// признака для неё не заводится — правило одно, значит и флаг один.
    static var isSyntheticRun: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    /// Каталог на диске, куда `CompositeModelStore` кладёт бандлы моделей — тот же экземпляр,
    /// из которого построен `modelStore` (см. `init`). Хранится отдельным свойством ради
    /// `switchModel(to:)`: ей нужен именно `ModelStorage`, а не диспетчер `ModelStore`,
    /// чтобы передать его в `ASREngineFactory.make(for:storage:)`.
    let storage: ModelStorage?

    /// Фабрика движка по модели — подставляется тестами тем же приёмом, что и `capture` ниже:
    /// `switchModel(to:)` проверяется без реальной загрузки CoreML-моделей с диска. Дефолт —
    /// настоящий `ASREngineFactory.make(for:storage:)`.
    let engineFactory: (ModelDescriptor, ModelStorage) -> ASREngine

    /// Наблюдатель за папкой (R24, R26, R27) — живёт, пока `preferences.watchedFolderPath`
    /// назначен; `nil`, если папка не выбрана. Пересобирается целиком, а не мутируется на месте
    /// (`startFolderWatchingIfNeeded()`) — смена пути и есть новая папка для наблюдения, у
    /// `FolderWatcher` нет метода «переключить каталог».
    /// Без `private` по той же причине, что и `hotkey`: наблюдатель за папкой целиком живёт
    /// в `AppEnvironment+FolderWatch.swift`.
    var folderWatcher: FolderWatcher?

    /// Задача, вычитывающая `folderWatcher?.events` — хранится, иначе структурированная
    /// параллельность отменит её сразу же по выходу из области видимости, где она создана.
    var folderWatchTask: Task<Void, Never>?

    /// `capture`/`engine`/`engineFactory` подставляются только тестами. Значения по умолчанию
    /// собираются ВНУТРИ инициализатора, а не в списке параметров: выражение по умолчанию
    /// вычисляется вне изоляции актора, а `MicrophoneCapture` изолирован `MainActor`.
    /// `defaults` — тем же приёмом, что `mcpSocketDirectory` ниже: тесты MCP-контура читают и
    /// пишут `preferences.mcpEnabled` ради `reconfigureMCPSocket()`, и без изолированного
    /// `UserDefaults(suiteName:)` они делили бы ключ `mcpEnabled` в `.standard` друг с другом —
    /// Swift Testing выполняет тесты параллельно, и один видел бы значение, поставленное другим
    /// (REV-15). Продакшен получает `.standard` неявно, как и раньше.
    init(
        appState: AppState,
        capture: AudioCapture? = nil,
        engine: ASREngine? = nil,
        engineFactory: ((ModelDescriptor, ModelStorage) -> ASREngine)? = nil,
        vocabularyStore: VocabularyStoring? = nil,
        mcpSocketDirectory: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.appState = appState
        self.preferences = AppPreferences(defaults: defaults)
        self.dictationModes = DictationModes(defaults: defaults)
        self.capture = capture ?? MicrophoneCapture()
        self.engine = engine
        self.engineFactory = engineFactory ?? Self.guardedEngine

        // Офлайн-режим FluidAudio устанавливается здесь, при сборке приложения, а не
        // побочным эффектом конструктора одного из движков. Раньше его выставлял только
        // `FluidAudioASREngine.init`, и если активной моделью за сессию оказывалась Whisper
        // или SenseVoice, процессный флаг так и оставался снятым до первой установки —
        // гарантия R13 держалась на том, какую модель выбрал человек. Теперь она не зависит
        // от выбора вовсе.
        ModelDownloadScope.enableOfflineMode()

        self.storage = try? ModelStorage()
        self.modelStore = self.storage.map { CompositeModelStore(storage: $0) }
        let history = try? TranscriptHistory()
        self.history = history

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: self.capture.levelProvider))
        self.panel = panel

        // Уведомление о нештатном (подмена микрофона) обязано найти человека и тогда, когда
        // панели на экране нет: в видах `mini` и `none` подписи под волной не существует, и
        // без этого канала сообщение потерялось бы молча (AC8).
        let recordingNotices = Self.isSyntheticRun ? nil : RecordingNoticeNotifier()
        self.recordingNotices = recordingNotices
        panel.externalNotice = { [weak recordingNotices] text in
            recordingNotices?.deliver(text)
        }

        self.hotkey = EventTapHotkeyMonitor(bindings: preferences.shortcuts)

        // Апдейтер спрашивает у состояния приложения, открыто ли хоть одно окно: от этого
        // зависит, поднимать ли иконку в Dock перед показом окна обновления и гасить ли её
        // после (R7, AC3). Замыканием, а не ссылкой на `AppState`, — апдейтеру нужен один
        // булев ответ, а не всё состояние.
        self.updates = Self.isSyntheticRun
            ? nil
            : SparkleUpdateController(openWindowCheck: { appState.hasOpenWindow })

        // Единственная точка сборки очереди файлов/ссылок (Task 28, R11): `mediaStorage` —
        // один и тот же экземпляр для очереди и для YouTube-загрузчика намеренно (см.
        // doc-комментарий `YouTubeAudioSource.downloadAudio`) — уборка временных файлов не
        // должна знать, кто именно из двух producer'ов их оставил.
        let mediaStorage = TemporaryMediaStorage()
        let fileTranscriptStore = Self.isSyntheticRun ? nil : try? FileTranscriptStore()
        self.fileTranscriptStore = fileTranscriptStore
        let recordingStore = Self.isSyntheticRun ? nil : try? RecordingStore()
        self.recordingStore = recordingStore
        self.historyPruners = ([history, fileTranscriptStore, recordingStore] as [HistoryPruning?]).compactMap { $0 }

        let queueStore = Self.isSyntheticRun ? nil : try? TranscriptionQueueStore()
        if let fileTranscriptStore, let queueStore, let storage = self.storage {
            self.transcriptionQueue = TranscriptionQueue(
                transcriber: Self.makeFileTranscriber(storage: storage),
                speakerDetection: Self.makeSpeakerDetection(store: fileTranscriptStore, defaults: defaults),
                transcriptStore: fileTranscriptStore,
                queueStore: queueStore,
                mediaStorage: mediaStorage,
                youtubeAudioSource: YouTubeAvailability.isEnabled
                    ? YouTubeKitAudioSource(temporaryStorage: mediaStorage)
                    : nil,
                notifier: CompletionNotifier(isWindowActive: { NSApp.isActive }),
                appState: appState
            )
        } else {
            if !Self.isSyntheticRun { logger.error("Application Support unavailable for transcription queue") }
            self.transcriptionQueue = nil
        }

        // Словарь пользователя (R3, R26-R28): хранилище тем же приёмом, что `queueStore` выше,
        // и сразу заряженный им снимок — читать словарь с диска на каждую фразу нельзя, это
        // горячий путь диктовки (см. `VocabularyPostProcessor`).
        self.vocabularyStore = vocabularyStore ?? (Self.isSyntheticRun ? nil : try? VocabularyStore())
        self.mcpSocketDirectory = mcpSocketDirectory ?? Self.defaultMCPSocketDirectory()
        vocabularyPostProcessor.reload(entries: Self.vocabularyEntries(from: self.vocabularyStore))
        self.translation = Self.makeTranslationServices(synthetic: Self.isSyntheticRun)

        // Словарь и язык — очереди файлов, ссылок и записей, а не только диктовке (см.
        // `shareDictationSettingsWithQueue`). Отдельным методом, а не двумя строками здесь:
        // обе зависимости строятся методами экземпляра, а из середины `init` звать методы
        // `self` нельзя — значит, обе всё равно ждут этой точки, и держать их вместе честнее.
        shareDictationSettingsWithQueue()

        // Поднимает наблюдателя за папкой, если путь уже был выбран в прошлом сеансе (R24).
        // Все хранимые свойства к этой строке уже присвоены — `self` можно захватывать.
        assembleMCP()
        assembleCallRecording()

        if !Self.isSyntheticRun {
            startFolderWatchingIfNeeded()
            pruneHistory()
            reconfigureMCPSocket()
            healMCPClientPaths()
        }
    }

    /// Поднимает конвейер, если для этого есть всё необходимое.
    ///
    /// Вызывается и после онбординга, и при обычном запуске. Повторный вызов безопасен:
    /// уже поднятый конвейер второй раз не собирается. Активная модель резолвится через
    /// `ActiveModelLogic.resolve(stored:installed:)` (R9, R12), а не захардкожена, как раньше:
    /// сохранённый выбор переживает перезапуск (AC4), а если сохранённая модель больше не
    /// установлена (удалена между запусками), резолвер сам откатывается на первую установленную.
    /// Файловый транскрайбер очереди — на **активной** модели человека.
    ///
    /// Раньше здесь стоял `FluidAudioFileTranscriber()` без параметров, то есть Parakeet v3
    /// навсегда: человек, выбравший в библиотеке Whisper, получал его только в диктовке, а свои
    /// файлы и записи созвонов по-прежнему читал Parakeet — без единой надписи об этом.
    ///
    /// Список установленных моделей и активный выбор берутся замыканиями, а не ссылками: и то и
    /// другое меняется, пока приложение работает, и снимок, взятый при сборке графа, устарел бы к
    /// первой же установке модели. `CompositeModelStore` и `AppPreferences` создаются заново по
    /// месту — оба значимые обёртки над общим состоянием (диск и `UserDefaults`), тот же приём,
    /// что в `AppEnvironment+MCP`.
    private static func makeFileTranscriber(storage: ModelStorage) -> FileTranscribing {
        ActiveModelFileTranscriber(
            storage: storage,
            installedModels: { CompositeModelStore(storage: storage).installedModels() },
            activeModelIdentifier: { AppPreferences().activeModelIdentifier },
            modelLanguage: { AppPreferences().language(forModel: $0) }
        )
    }

    func activateDictation() async {
        guard coordinator == nil else { return }
        // История проверяется без привязки к имени: сам объект здесь не нужен (его берёт
        // `startCoordinator(engine:)`), но отказать нужно ДО `engine.prepare()` — первая
        // подготовка модели занимает минуты, и падать после неё из-за недоступной истории
        // значило бы заставить человека ждать впустую.
        guard let modelStore, history != nil, let storage else {
            logger.error("dictation cannot start: model storage or history is unavailable")
            return
        }
        guard let activeModel = ActiveModelLogic.resolve(
            stored: preferences.activeModelIdentifier,
            installed: modelStore.installedModels()
        ) else {
            logger.info("dictation not started: no speech model is installed yet")
            return
        }

        let engine = engineFactory(activeModel, storage)
        do {
            try await engine.prepare()
        } catch {
            logger.error("ASR engine failed to prepare: \(String(describing: error), privacy: .public)")
            return
        }
        self.engine = engine

        // Первая подготовка модели прошла — дальше она поднимается быстро (см.
        // `rememberPreparedModel(_:)`). Идентификатор активной модели здесь не пишется: его
        // и так только что прочитали из настроек.
        rememberPreparedModel(activeModel)

        // Устройство ввода восстанавливается из настроек до первой записи, иначе первая
        // диктовка после перезапуска шла бы мимо выбранного микрофона (R4, AC3).
        try? capture.selectInputDevice(uid: preferences.inputDeviceUID)
        capture.onDeviceChange = { [weak self] outcome in
            guard let self else { return }
            // AC6: молчаливого исхода не бывает — `.resumed` идёт на панель, `.failed` — в
            // `appState.lastError`, как и раньше (`DeviceChangeNoticeLogic` выше).
            if let notice = DeviceChangeNoticeLogic.panelNotice(for: outcome) {
                self.panel.showNotice(notice)
            }
            if let message = DeviceChangeNoticeLogic.errorMessage(for: outcome) {
                self.appState.lastError = message
            }
        }

        guard let newCoordinator = startCoordinator(engine: engine) else { return }

        secureInput.onStateChange = { [weak self] state in
            guard let self else { return }
            let survives = self.preferences.shortcuts.survivesSecureInput
            self.appState.lastError = SecureInputExplanation.text(
                for: state,
                shortcutsSurviveSecureInput: survives
            )
        }
        secureInput.start()

        self.coordinator = newCoordinator
    }

}
