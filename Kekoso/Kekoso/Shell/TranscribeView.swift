//
//  TranscribeView.swift
//  Kekoso
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Наблюдение очереди

/// Ретранслятор `TranscriptionQueue.$jobs` для вью. `@StateObject`/`@ObservedObject` не
/// принимают `Optional`-обёрнутый `ObservableObject` напрямую, а очередь инжектируется
/// опционально — тем же приёмом, что и `store: ModelStore?` у `ModelsLibraryView` (её
/// doc-комментарий): раздел должен превьюшиться и собираться без живой очереди с её тяжёлыми
/// зависимостями (`FileTranscribing`, `FileTranscriptStoring`, `TemporaryMediaStoring`).
/// `nil`-очередь превращает `enqueue`/`cancel` в no-op, а список задач остаётся пустым.
@MainActor
final class TranscribeQueueObserver: ObservableObject {
    @Published private(set) var jobs: [TranscriptionJob] = []

    private let queue: TranscriptionQueue?
    var speakerDetection: SpeakerDetection? { queue?.speakerDetection }
    private var subscription: AnyCancellable?

    init(queue: TranscriptionQueue?) {
        self.queue = queue
        jobs = queue?.jobs ?? []
        subscription = queue?.$jobs.sink { [weak self] jobs in
            self?.jobs = jobs
        }
    }

    func enqueue(_ urls: [URL]) {
        for url in urls {
            queue?.enqueue(.file(url))
        }
    }

    /// Ставит ссылку в очередь тем же путём, что и файлы — единственная разница в `JobSource`,
    /// который дальше проводит очередь через её собственную сетевую фазу (R18, `TranscriptionQueue.prepareAudio`).
    func enqueueLink(_ url: URL) {
        queue?.enqueue(.link(url))
    }

    /// Дозагружает названия задачам-ссылкам, которые их не получили, — см.
    /// `TranscriptionQueue.backfillMissingTitles`.
    func backfillMissingTitles() async {
        await queue?.backfillMissingTitles()
    }

    func cancel(_ jobID: UUID) {
        queue?.cancel(jobID)
    }

    /// Убирает завершённую строку из списка — no-op на активной задаче и без живой очереди,
    /// тем же приёмом, что `enqueue`/`cancel` (см. doc-комментарий класса): само правило
    /// «удаляется только терминальная» держит `TranscriptionQueue.remove`.
    func remove(_ jobID: UUID) {
        queue?.remove(jobID)
    }

    /// Убирает разом все завершённые строки — кнопка «Clear finished» над списком.
    func removeFinished() {
        queue?.removeFinished()
    }

    /// Сколько строк уберёт «Clear finished» — по нему кнопка и показывается.
    var finishedCount: Int {
        TranscriptionQueueLogic.finishedCount(in: jobs)
    }

    /// Меняет язык-подсказку строки задачи (R12, Task 25) — no-op на активной/терминальной
    /// фазе и без живой очереди, тем же приёмом, что `enqueue`/`cancel` (см. doc-комментарий
    /// класса): `TranscriptionQueue.setLanguage` сама уважает `TranscribeViewLogic.isLanguageEditable`.
    func setLanguage(_ language: ASRLanguage?, for jobID: UUID) {
        queue?.setLanguage(language, for: jobID)
    }
}

// MARK: - Вью

/// Раздел `Transcribe` (R1, R2): зона перетаскивания, кнопка выбора файлов и список очереди.
///
/// Поле ссылки YouTube (R18) и папка-наблюдатель (R24) в этой задаче не делаются — Task 14
/// ограничен приёмом локальных файлов и их очередью. Строка очереди у завершённой задачи несёт
/// меню выгрузки TXT/SRT/VTT и копирования текста (Task 15, R15) — само хранилище расшифровок
/// читается по требованию, при нажатии, а не наблюдается постоянно: список записей не входит
/// в реактивное состояние экрана, только `TranscribeQueueObserver.jobs`.
struct TranscribeView: View {
    /// Не `private`: список очереди вынесен в `TranscribeQueueList.swift` — тем же приёмом и
    /// по той же причине, что `transcriptStore`/`exportMessage` ниже (длина этого файла и тела
    /// структуры в пределах базового долга swiftlint), а `private` в Swift ограничивает доступ
    /// файлом, не типом.
    @StateObject var observer: TranscribeQueueObserver
    @State var previewRecord: FileTranscriptRecord?
    @State private var rejectionMessage: String?
    /// Не `private`: обновляется расширением `TranscribeExportActions.swift` (см. doc-комментарий
    /// `transcriptStore` выше).
    @State var exportMessage: String?
    @State private var isTargeted = false
    @State private var linkText = ""
    @State private var linkErrorMessage: String?

    /// Настройки — только для пути к папке-наблюдателю (R24, R25, R27), тем же приёмом
    /// `@State private var preferences = AppPreferences()`, что держит `ConfigurationView`.
    /// Само наблюдение (`FolderWatcher`) сюда не подключается — оно живёт в `AppEnvironment`
    /// (Task 28), этот экран только читает/пишет настройку и сообщает о смене через
    /// `onWatchedFolderChanged`, чтобы живой наблюдатель пересобрался на новый путь.
    @State private var preferences = AppPreferences()
    @State private var watchedFolderPath: String?

    /// Модели, установленные прямо сейчас — для предложения установить модель (AC12).
    /// Читается при создании вью (см. `init`), а не живёт реактивной подпиской на `modelStore`,
    /// у которого её и нет: раздел создаётся заново на каждый вход в него, значит снимок и так
    /// свежий, а установка модели идёт через соседний раздел, после которого сюда возвращаются.
    @State private var installedModels: [ModelDescriptor] = []

    /// Языки, из которых можно выбрать подсказку для строки очереди, — те, что понимает
    /// **активная** модель. Не `private`: пикер строки живёт в расширении
    /// `TranscribeQueueList.swift`.
    ///
    /// Очередь распознаёт активной моделью (`ActiveModelFileTranscriber`), поэтому и список
    /// языков берётся у неё, а не общим каталогом: предложить строке японский, когда активна
    /// Parakeet, значило бы предложить выбор, который движок молча проигнорирует. Пустой
    /// список — пикера в строке нет вовсе.
    var queueLanguages: [ASRLanguage] {
        ActiveModelLogic.resolve(
            stored: preferences.activeModelIdentifier,
            installed: installedModels
        )?.selectableLanguages ?? []
    }

    /// Не `private`: читается расширением `TranscribeExportActions.swift`, куда вынесена
    /// выгрузка/копирование расшифровки — единственный способ держать длину этого файла и тела
    /// структуры в пределах базового долга swiftlint (тот же приём, что применялся в волне 8,
    /// см. её doc-комментарий).
    let calls: CallRecordingCoordinator?
    let transcriptStore: FileTranscriptStoring?

    /// Хранилище моделей — только для предложения установить модель (AC12), когда очередь ещё
    /// не может распознавать. Само распознавание модель не трогает напрямую: `nil` по умолчанию,
    /// тем же приёмом, что и `queue`/`transcriptStore` ниже.
    private let modelStore: ModelStore?

    /// Переключает главное окно на раздел Models library — тем же приёмом проброса замыканием,
    /// что и `onPurchase` у `SidebarView`: `TranscribeView` не знает про `SidebarSection`,
    /// решение, куда переключиться, остаётся у `MainWindowView`.
    private let onGoToModelsLibrary: () -> Void

    /// Файлы «Открыть с помощью» / Services (R1, AC4), уже отобранные `MainWindowView` для
    /// этого раздела (`AppEnvironment.pendingFileURLs`) — обрабатываются один раз при появлении
    /// вью тем же путём, что и перетаскивание (`handleIncoming`), чтобы неподдерживаемый формат
    /// показал то же сообщение об отказе, а не молча пропал.
    private let initialURLs: [URL]
    private let onInitialURLsConsumed: () -> Void

    /// Сообщает `AppEnvironment`, что настройка папки-наблюдателя изменилась (выбор новой папки
    /// или отключение) — тем же приёмом, что `MainWindowView.onHotkeyChanged`: сама настройка
    /// уже записана в `AppPreferences` к моменту вызова, здесь только сигнал пересобрать живого
    /// наблюдателя. По умолчанию no-op — раздел остаётся собираемым и превьюшимым без сборки.
    private let onWatchedFolderChanged: () -> Void

    /// `queue`/`transcriptStore` — `nil` по умолчанию: как и `ModelsLibraryView(store:)`,
    /// раздел остаётся собираемым и превьюшимым без живых зависимостей.
    init(
        queue: TranscriptionQueue? = nil,
        calls: CallRecordingCoordinator? = nil,
        transcriptStore: FileTranscriptStoring? = nil,
        modelStore: ModelStore? = nil,
        initialURLs: [URL] = [],
        onInitialURLsConsumed: @escaping () -> Void = {},
        onWatchedFolderChanged: @escaping () -> Void = {},
        onGoToModelsLibrary: @escaping () -> Void = {}
    ) {
        _observer = StateObject(wrappedValue: TranscribeQueueObserver(queue: queue))
        self.calls = calls
        self.transcriptStore = transcriptStore
        self.modelStore = modelStore
        self.initialURLs = initialURLs
        self.onInitialURLsConsumed = onInitialURLsConsumed
        self.onWatchedFolderChanged = onWatchedFolderChanged
        self.onGoToModelsLibrary = onGoToModelsLibrary
        _watchedFolderPath = State(initialValue: AppPreferences().watchedFolderPath)
        // Список установленных моделей — здесь, а не в `.task`: тот выполняется после первого
        // кадра, и раздел успевал мигнуть предложением «Parakeet model not installed» человеку,
        // у которого модель стоит. Обвинение в непоставленной модели — последнее, что можно
        // показывать наугад, поэтому проверка (несколько обращений к файловой системе) стоит
        // до первой отрисовки, а не после неё.
        _installedModels = State(initialValue: modelStore?.installedModels() ?? [])
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Transcribe")
                    .font(.largeTitle.weight(.semibold))

                // AC12: без установленной модели раздел не молчит и не показывает пустой экран
                // — предложение стоит первым, до зоны перетаскивания, чтобы быть замеченным
                // раньше, чем человек попробует поставить файл в очередь и получит по нему отказ.
                if !isModelInstalled {
                    modelMissingNotice
                }

                dropZone

                // Целиком отсутствует под `YouTubeAvailability.isEnabled == false` (AC22,
                // Done задачи 22) — не «есть, но неактивно», сама View не собирается в дерево.
                if YouTubeAvailability.isEnabled {
                    linkField
                }

                if let detection = observer.speakerDetection {
                    SpeakerDetectionView(detection: detection)
                }

                folderWatchSection

                if let rejectionMessage {
                    Text(rejectionMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(KekosoTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let exportMessage {
                    Text(exportMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(KekosoTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !observer.jobs.isEmpty {
                    queueList
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: consumeInitialURLsIfNeeded)
        .sheet(item: $previewRecord) { SpeakerTranscriptView(record: $0) }
        // Названия задач-ссылок, оставшихся без него (задача завершилась версией приложения,
        // где названий ещё не было, — второй раз через скачивание она не пойдёт).
        .task { await observer.backfillMissingTitles() }
    }

    /// AC12 — установлена ли модель, которой распознаёт очередь.
    private var isModelInstalled: Bool {
        TranscribeViewLogic.isTranscriptionModelInstalled(installedModels)
    }

    /// Предложение установить модель (AC12) — тот же язык, что `ModelsLibraryView.emptyNotice`
    /// (`warning`-заголовок, вторичный текст, действие кнопкой), но со своим текстом: здесь
    /// причина — нельзя распознавать файлы, а не «библиотека моделей пуста».
    private var modelMissingNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(TranscribeViewLogic.modelMissingTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.warning)
            Text(TranscribeViewLogic.modelMissingExplanation)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Go to Models Library") { onGoToModelsLibrary() }
                .glassButton(emphasis: .prominent)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 30))
                .foregroundStyle(KekosoTheme.textTertiary)
            Text("Drop an audio or video file here")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
            Text("Kekoso opens: \(SupportedMediaTypes.extensions.joined(separator: ", "))")
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .multilineTextAlignment(.center)
            Button("Choose Files…") { chooseFiles() }
                .glassButton(emphasis: .prominent)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        // `highlighted`, а не своя обводка: `kekosoBlock(highlighted:)` уже красит акцентом
        // (`KekosoTheme.accent`) вместо обычного `stroke` — тот же язык, что у выбранной строки
        // где-либо ещё в приложении, а не второй способ показать «активно» рядом с первым.
        .kekosoBlock(highlighted: isTargeted)
        .dropDestination(for: URL.self) { urls, _ in
            handleIncoming(urls)
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
        }
    }

    /// Поле ссылки YouTube (R18) — вставленный текст разбирает `TranscribeViewLogic.linkSubmission`,
    /// сеть эта вью сама не трогает: результат уходит в очередь тем же путём, что и файлы
    /// (`observer.enqueueLink`).
    private var linkField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Or paste a YouTube link")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
            HStack(spacing: 8) {
                TextField("https://youtube.com/watch?v=…", text: $linkText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submitLink)
                Button("Add") { submitLink() }
                    .glassButton(emphasis: .prominent)
                    .disabled(linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let linkErrorMessage {
                Text(linkErrorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .kekosoBlock()
    }

    /// Настройка папки-наблюдателя (R24, R25, R27) — выбор только через `NSOpenPanel`: сам
    /// выбор в панели даёт TCC-доступ без системного промпта (research.md Pitfall 18), поэтому
    /// в этом разделе нет другого способа назначить папку. Состояние читает
    /// `FolderWatchLogic.watchedFolderState`, а не голый `watchedFolderPath == nil` — «папка не
    /// выбрана» и «папка выбрана, но недоступна» показывают разный текст и разное действие.
    private var folderWatchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Watched folder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)

            switch FolderWatchLogic.watchedFolderState(
                path: watchedFolderPath,
                isReachable: isWatchedFolderReachable
            ) {
            case .notConfigured:
                Text("New files dropped into a folder you choose are queued automatically.")
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.textSecondary)
                Button("Choose Folder…") { chooseWatchedFolder() }
                    .glassButton(emphasis: .prominent)
            case .available(let url):
                HStack(spacing: 8) {
                    Text(url.path)
                        .font(.system(size: 12))
                        .foregroundStyle(KekosoTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Disable") { disableWatchedFolder() }
                        .glassButton()
                }
            case .unavailable(let url):
                Text("“\(url.lastPathComponent)” is unavailable. It may have been disconnected, deleted, or moved.")
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Disable") { disableWatchedFolder() }
                    .glassButton()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    // `exportMenu(for:)` живёт в `TranscribeExportActions.swift` вместе с остальной выгрузкой
    // расшифровки (R15) — см. doc-комментарий `transcriptStore` про причину разнесения по файлам.

    private func handleIncoming(_ urls: [URL]) {
        let outcome = TranscribeViewLogic.evaluate(urls)
        rejectionMessage = outcome.rejectionMessage
        observer.enqueue(outcome.accepted)
    }

    /// Принимает файлы «Открыть с помощью» / Services (R1, AC4), переданные при открытии раздела
    /// (`initialURLs`). Одноразово — `onInitialURLsConsumed()` просит `AppEnvironment` очистить
    /// `pendingFileURLs`, иначе то же значение подхватилось бы снова при повторном появлении вью
    /// (например, при уходе на другой раздел и возврате на Transcribe).
    private func consumeInitialURLsIfNeeded() {
        guard !initialURLs.isEmpty else { return }
        handleIncoming(initialURLs)
        onInitialURLsConsumed()
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = SupportedMediaTypes.types
        guard panel.runModal() == .OK else { return }
        handleIncoming(panel.urls)
    }

    // MARK: - Папка-наблюдатель (R24, R25, R27)

    /// `canChooseDirectories = true`, `canChooseFiles = false` — единственная разница с
    /// `chooseFiles()`: панель здесь выбирает контейнер, не сами медиафайлы. Сам факт выбора
    /// в этой панели и есть выдача TCC-доступа (research.md Pitfall 18) — больше ничего сверх
    /// сохранения пути делать не нужно.
    private func chooseWatchedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        preferences.watchedFolderPath = url.path
        watchedFolderPath = url.path
        onWatchedFolderChanged()
    }

    /// Отключает папку-наблюдатель (Done задачи). Список уже обработанных файлов не
    /// сбрасывается: идентификатор в нём несёт полный путь (`FolderWatchLogic.ProcessedFileID`),
    /// поэтому при повторном включении той же папки уже обработанные файлы по-прежнему не
    /// попадут в очередь заново, а для другой папки записи прежней просто не совпадут ни с чем.
    private func disableWatchedFolder() {
        preferences.watchedFolderPath = nil
        watchedFolderPath = nil
        onWatchedFolderChanged()
    }

    /// Достижимость сохранённого пути на диске — единственное обращение к файловой системе
    /// в этой настройке, вынесенное сюда, а не в `FolderWatchLogic.watchedFolderState`: та
    /// остаётся чистой функцией без единого обращения к диску (её doc-комментарий), тем же
    /// разделением, что держит `FolderWatcher` вокруг неё.
    private var isWatchedFolderReachable: Bool {
        guard let watchedFolderPath else { return false }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: watchedFolderPath, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    /// Ставит распознанную ссылку в очередь, показывает отказ, если не распознана, и в обоих
    /// случаях очищает поле после успеха, но не после отказа — человек должен видеть, что́
    /// именно он вставил, чтобы понять, что исправить.
    private func submitLink() {
        switch TranscribeViewLogic.linkSubmission(for: linkText) {
        case .accepted(let url):
            observer.enqueueLink(url)
            linkText = ""
            linkErrorMessage = nil
        case .rejected(let message):
            linkErrorMessage = message
        }
    }

    // Выгрузка расшифровки (R15) — `exportTranscript(of:format:)`, `copyTranscript(of:)`,
    // `loadRecord(for:)`, `TranscriptLookup` — в `TranscribeExportActions.swift`.
}

#Preview("Transcribe") {
    TranscribeView()
        .frame(width: 640, height: 480)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
