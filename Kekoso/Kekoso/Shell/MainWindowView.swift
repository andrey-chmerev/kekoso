//
//  MainWindowView.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Главное окно: сайдбар с разделами и область содержимого.
struct MainWindowView: View {
    /// Хранилище моделей для раздела Models library.
    let modelStore: ModelStore?

    /// Хранилище пользовательского словаря для раздела Vocabulary (R11). `nil` — тем же
    /// приёмом мягкого отсутствия, что `modelStore` и `transcriptionQueue`: раздел остаётся
    /// собираемым и превьюшимым без живого хранилища, а экран сам покажет, что писать некуда.
    let vocabularyStore: VocabularyStoring?

    /// Сигнал конвейеру, что словарь изменился (R3). Без него после правки или импорта живая
    /// диктовка продолжала бы работать по старому снимку словаря — требование «замена
    /// применяется в постобработке» было бы закрыто только на бумаге. Замыканием, тем же
    /// приёмом проброса, что `onHotkeyChanged` и `onWatchedFolderChanged`.
    var onVocabularyChanged: () -> Void = {}

    /// Очередь распознавания файлов и ссылок для раздела Transcribe (R1, R2, Task 14). `nil` —
    /// тем же приёмом, что и `modelStore`: раздел остаётся собираемым и превьюшимым без живой
    /// очереди с её тяжёлыми зависимостями.
    let transcriptionQueue: TranscriptionQueue?

    /// Конвейер записи созвонов. `nil` — он не поднялся (например, приложение стартовало в
    /// урезанном режиме), и раздел обязан всё равно открываться, объясняя человеку положение
    /// дел: правило мягкого отсутствия действует и здесь.
    let callRecordingCoordinator: CallRecordingCoordinator?

    /// Хранилище готовых расшифровок файлов для выгрузки/копирования в разделе Transcribe
    /// (R15, R17, Task 28). Тот же приём мягкого отсутствия, что `transcriptionQueue`.
    let transcriptStore: FileTranscriptStoring?

    /// Превью и тесты не требуют живого подключения MCP или доступа к ключам.
    var makeMCPView: () -> MCPView = { MCPView() }
    var makeModesView: @MainActor () -> DictationModesView

    /// По умолчанию `.placeholder`: дефолтные вьюхи без живого ключа и сети (превью, тесты).
    var integrationsSection: IntegrationsSection = .placeholder

    /// Применение изменённого хоткея к живому монитору.
    let onHotkeyChanged: () -> Void

    /// Идёт ли прямо сейчас запись нового сочетания в настройках. Пока идёт — глобальные
    /// сочетания заглушены, иначе человек, назначающий правый ⌘, вместо настройки начал бы
    /// диктовать. Пробрасывается тем же приёмом, что `onHotkeyChanged`.
    let onRecordingShortcutChanged: (Bool) -> Void

    /// Сигнал разделу Transcribe пересобрать живого наблюдателя за папкой после того, как
    /// настройка уже изменилась (Task 28) — тем же приёмом проброса, что `onHotkeyChanged`.
    let onWatchedFolderChanged: () -> Void

    /// Устройства ввода для раздела настроек: снимок доступных устройств, устройство,
    /// с которого запись идёт фактически, применение выбора и живой поток списка. Все четыре
    /// пробрасываются насквозь из `AppEnvironment` — сайдбар и остальные разделы про звук
    /// ничего не знают.
    let availableDevices: () -> [AudioInputDevice]
    let currentDevice: () -> AudioInputDevice?
    let selectDevice: (String?) throws -> Void

    /// Переключение активной модели распознавания с подъёмом движка
    /// (`AppEnvironment.switchModel(to:)`). Прокидывается сюда тем же приёмом, что и
    /// `selectDevice`: раздел Models library не должен знать про `AppEnvironment`, но и
    /// писать идентификатор в настройки в обход конвейера он не имеет права — так бейдж
    /// «active» переезжал бы, а диктовка шла бы прежней моделью до перезапуска (R10).
    ///
    /// `@MainActor` в типе — не украшение: без него частичное применение
    /// `environment.switchModel` (метод `@MainActor`-класса) приводится к `nonisolated`-типу
    /// через thunk, и тело смены модели исполняется вне главного актора, хотя трогает и
    /// `AppPreferences`, и координатор диктовки, и фабрику движков. Ровно на этом пути
    /// приложение падало с `EXC_BAD_ACCESS` (см. doc-комментарий `ASREngine`).
    let switchModel: @MainActor (ModelDescriptor) async -> ModelSwitchOutcome

    /// Идёт ли запись — для того, чтобы «Make active» была видимо недоступна с объяснением
    /// **до** клика (AC5), а не отвечала отказом после него.
    let isRecording: () -> Bool

    /// Поднималась ли модель на этой машине раньше (`AppEnvironment.hasPreparedModel(_:)`) —
    /// от этого зависит, предупредит ли раздел о минутах ожидания при первой подготовке.
    let hasPreparedModel: (ModelDescriptor) -> Bool
    let deviceListChanges: () -> AsyncStream<[AudioInputDevice]>

    /// Раздел настроек получает обновления через протокол, без зависимости от Sparkle.
    let updates: () -> (any UpdateChecking)?

    /// Автозапуск при входе в систему и уборка истории по сроку — пробрасываются насквозь
    /// в раздел Configuration тем же приёмом, что апдейтер: окно про `SMAppService`
    /// и про хранилища истории не знает.
    let loginItem: (any LoginItemControlling)?

    /// Плеер звуков границ записи — тот же экземпляр, что слышно при диктовке: раздел
    /// Sound Effects проигрывает им превью выбранного набора.
    let sounds: (any SoundEffectPlaying)?

    /// Применить новый срок хранения к уже лежащей на диске истории.
    let onHistoryRetentionChanged: () -> Void
    let onPreviewRecordingMascot: () -> Void
    /// Файлы из «Открыть с помощью» / Services (R1, AC4), ещё не поставленные в очередь —
    /// снимок `AppEnvironment.pendingFileURLs`, разобранный `AppDelegate` снаружи (см. его
    /// doc-комментарий). Непустое значение переключает раздел на `Transcribe` и передаётся
    /// туда же для постановки в очередь; `onPendingFileURLsConsumed` сообщает наверх, что можно
    /// очистить снимок, — иначе тот же файл подхватился бы снова при следующей смене раздела.
    var pendingFileURLs: [URL] = []

    /// Вызывается сразу после того, как `pendingFileURLs` переданы разделу `Transcribe`.
    var onPendingFileURLsConsumed: () -> Void = {}

    @State private var selection: SidebarSection = .home
    @State private var isShowingAbout = false

    init(
        modelStore: ModelStore? = nil,
        vocabularyStore: VocabularyStoring? = nil,
        onVocabularyChanged: @escaping () -> Void = {},
        transcriptionQueue: TranscriptionQueue? = nil,
        callRecordingCoordinator: CallRecordingCoordinator? = nil,
        transcriptStore: FileTranscriptStoring? = nil,
        makeMCPView: @escaping () -> MCPView = { MCPView() },
        makeModesView: @escaping @MainActor () -> DictationModesView = { DictationModesView(modes: DictationModes()) },
        integrationsSection: IntegrationsSection = .placeholder,
        onHotkeyChanged: @escaping () -> Void = {},
        onRecordingShortcutChanged: @escaping (Bool) -> Void = { _ in },
        onWatchedFolderChanged: @escaping () -> Void = {},
        availableDevices: @escaping () -> [AudioInputDevice] = { [] },
        currentDevice: @escaping () -> AudioInputDevice? = { nil },
        selectDevice: @escaping (String?) throws -> Void = { _ in },
        switchModel: @escaping @MainActor (ModelDescriptor) async -> ModelSwitchOutcome = { _ in
            .prepareFailed(reason: Localized.text("Model switching is unavailable."))
        },
        isRecording: @escaping () -> Bool = { false },
        hasPreparedModel: @escaping (ModelDescriptor) -> Bool = { _ in true },
        deviceListChanges: @escaping () -> AsyncStream<[AudioInputDevice]> = { AsyncStream { $0.finish() } },
        updates: @escaping () -> (any UpdateChecking)? = { nil },
        loginItem: (any LoginItemControlling)? = nil,
        sounds: (any SoundEffectPlaying)? = nil,
        onHistoryRetentionChanged: @escaping () -> Void = {},
        onPreviewRecordingMascot: @escaping () -> Void = {},
        pendingFileURLs: [URL] = [],
        onPendingFileURLsConsumed: @escaping () -> Void = {}
    ) {
        self.modelStore = modelStore
        self.vocabularyStore = vocabularyStore
        self.onVocabularyChanged = onVocabularyChanged
        self.transcriptionQueue = transcriptionQueue
        self.callRecordingCoordinator = callRecordingCoordinator
        self.transcriptStore = transcriptStore
        self.makeMCPView = makeMCPView
        self.makeModesView = makeModesView
        self.integrationsSection = integrationsSection
        self.onHotkeyChanged = onHotkeyChanged
        self.onRecordingShortcutChanged = onRecordingShortcutChanged
        self.onWatchedFolderChanged = onWatchedFolderChanged
        self.availableDevices = availableDevices
        self.currentDevice = currentDevice
        self.selectDevice = selectDevice
        self.switchModel = switchModel
        self.isRecording = isRecording
        self.hasPreparedModel = hasPreparedModel
        self.deviceListChanges = deviceListChanges
        self.updates = updates
        self.loginItem = loginItem
        self.sounds = sounds
        self.onHistoryRetentionChanged = onHistoryRetentionChanged
        self.onPreviewRecordingMascot = onPreviewRecordingMascot
        self.pendingFileURLs = pendingFileURLs
        self.onPendingFileURLsConsumed = onPendingFileURLsConsumed
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(
                selection: $selection,
                onAbout: {
                    isShowingAbout.toggle()
                }
            )
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
        } detail: {
            detail
                .frame(minWidth: 520, minHeight: 420)
                .kekosoContentBackground()
        }
        .onAppear { routeToTranscribeIfNeeded(pendingFileURLs) }
        .onChange(of: integrationsSection.setup, initial: true) { _, setup in
            guard setup != nil else { return }
            isShowingAbout = false
            selection = .integrations
        }
        .onChange(of: pendingFileURLs) { _, urls in routeToTranscribeIfNeeded(urls) }
        .onChange(of: selection) { _, _ in
            isShowingAbout = false
        }
    }

    @ViewBuilder
    private var detail: some View {
        if isShowingAbout {
            AboutView()
        } else {
            switch selection {
            case .home:
                HomeView()
            case .startAI:
                StartWithAIView(openMCP: { selection = .mcp })
            case .mcp:
                makeMCPView()
            case .integrations:
                integrationsSection.integrations()
            case .modes:
                makeModesView()
            case .vocabulary:
                VocabularyView(
                    store: vocabularyStore,
                    onVocabularyChanged: onVocabularyChanged
                )
            case .recordings:
                if let callRecordingCoordinator {
                    RecordingsView(coordinator: callRecordingCoordinator)
                } else {
                    // Мягкое отсутствие, а не пустой экран: человек должен понимать, что
                    // раздел на месте, а не работает именно запись.
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Call recording is unavailable")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Kekoso could not set up call recording on this Mac.")
                            .font(.system(size: 12))
                            .foregroundStyle(KekosoTheme.textSecondary)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .transcribe:
                TranscribeView(
                    queue: transcriptionQueue, calls: callRecordingCoordinator,
                    transcriptStore: transcriptStore,
                    modelStore: modelStore,
                    initialURLs: pendingFileURLs,
                    onInitialURLsConsumed: onPendingFileURLsConsumed,
                    onWatchedFolderChanged: onWatchedFolderChanged,
                    onGoToModelsLibrary: { selection = .modelsLibrary }
                )
            case .configuration:
                ConfigurationView(
                    onHotkeyChanged: onHotkeyChanged,
                    onRecordingShortcutChanged: onRecordingShortcutChanged,
                    availableDevices: availableDevices,
                    currentDevice: currentDevice,
                    selectDevice: selectDevice,
                    deviceListChanges: deviceListChanges,
                    updates: updates,
                    sounds: sounds,
                    loginItem: loginItem,
                    onHistoryRetentionChanged: onHistoryRetentionChanged,
                    onPreviewRecordingMascot: onPreviewRecordingMascot
                )
            case .modelsLibrary:
                ModelsLibraryView(
                    store: modelStore,
                    switchModel: switchModel,
                    isRecording: isRecording,
                    hasPreparedModel: hasPreparedModel
                )
            case .history:
                HistoryView()
            case .support:
                SupportView()
            }
        }
    }

    private func routeToTranscribeIfNeeded(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        isShowingAbout = false
        selection = .transcribe
    }
}

/// Раздел, который в этой итерации не делается вовсе.
struct ComingSoonView: View {
    let section: SidebarSection

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: section.systemImage)
                .font(.system(size: 30))
                .foregroundStyle(KekosoTheme.textTertiary)
            Text(section.title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(KekosoTheme.textPrimary)
            Text("This section isn’t built yet. It’s listed here so you can see where Kekoso is going.")
                .font(.system(size: 13))
                .foregroundStyle(KekosoTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview("Главное окно") {
    MainWindowView()
    .frame(width: 900, height: 600)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
