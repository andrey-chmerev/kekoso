//
//  KekosoApp.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Точка входа Kekoso: живёт в меню-баре, без иконки в Dock (`LSUIElement = YES`
/// в Info.plist). Две независимые сцены-окна — главное и онбординг — объявлены через
/// `Window(id:)`, а не `WindowGroup`: `WindowGroup` плодит копии окна при повторном
/// открытии, а нам нужно ровно одно окно на роль.
///
/// Активационная политика стартует как `.accessory` и переключается в `.regular`, пока
/// открыто хотя бы одно окно: без этого пользователь не сможет вернуться в открытое окно
/// из Dock/⌘-Tab, потому что у приложения без Dock-иконки нет штатного способа получить
/// фокус обратно.
@main
struct KekosoApp: App {
    @StateObject private var appState: AppState
    @StateObject private var environment: AppEnvironment
    @State private var isMenuBarItemInserted = true
    @Environment(\.openWindow) private var openWindow

    /// AppKit принимает файлы из Finder и системного меню «Службы».
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate: AppDelegate

    init() {
        // Первой строкой, до сборки графа: вторая копия обязана уйти раньше, чем поднимет
        // глобальный тап и отберёт хоткеи у той, что уже работает (см. `SingleInstanceGuard`).
        SingleInstanceGuard.yieldIfAlreadyRunning()

        let appState = AppState()
        _appState = StateObject(wrappedValue: appState)
        let environment = AppEnvironment(appState: appState)
        _environment = StateObject(wrappedValue: environment)
        appDelegate.environment = environment
    }

    var body: some Scene {
        MenuBarExtra(isInserted: menuBarInsertion) {
            MenuBarContentView()
                .environmentObject(appState)
                .environmentObject(environment)
                .appLanguage()
        } label: {
            MenuBarLabelView()
                .environmentObject(appState)
                .environmentObject(environment)
                .appLanguage()
                .task { openLaunchWindow() }
        }

        Window("Kekoso", id: AppWindow.main.rawValue) {
            MainWindowContentView()
                .environmentObject(appState)
                .environmentObject(environment)
                .adaptiveColorScheme()
                .appLanguage()
                .mainWindowChrome()
                .onAppear { openedWindow(.main) }
                .onDisappear { closedWindow(.main) }
        }
        // Окно тянется только по высоте: ширина задана содержимым жёстко, а
        // `.contentSize` переносит границы содержимого прямо в min/max окна.
        // Полноэкранный режим снимается в `mainWindowChrome()` — SwiftUI такого не умеет.
        .windowResizability(.contentSize)
        // Команды разделов дублируют кнопки окна для доступа с клавиатуры (HIG).
        // Зависимости — из AppEnvironment; без очереди команды Transcribe неактивны.
        .commands {
            // «Check for Updates…» — после «About Kekoso», где команду ищут на macOS.
            // Дублирует меню иконки: строка меню нужна для Full Keyboard Access,
            // как и команды разделов ниже.
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    environment.updates?.checkForUpdates()
                }
                .disabled(environment.updates?.canCheckForUpdates != true)
            }

            TranscribeCommands(
                queue: environment.transcriptionQueue,
                transcriptStore: environment.fileTranscriptStore,
                calls: environment.recordingStore,
                chooseFiles: chooseFileForTranscription,
                onError: { message in appState.lastError = message }
            )

            CallRecordingCommands(coordinator: environment.callRecording) { environment.callRecordingMascot.preview() }
        }

        Window("Welcome to Kekoso", id: AppWindow.onboarding.rawValue) {
            OnboardingGateContentView()
                .environmentObject(appState)
                .environmentObject(environment)
                .appLanguage()
                .onAppear { openedWindow(.onboarding) }
                .onDisappear { closedWindow(.onboarding) }
        }
        // Заголовок окна скрыт, а размер фиксирован: онбординг — карточка, а не документ.
        // Кнопки окна остаются поверх содержимого намеренно, и под них оставлен отступ
        // (`KekosoTheme.titleBarInset`): убрать их значило бы отнять единственный способ
        // закрыть окно, а закрыть онбординг человек имеет право в любой момент.
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }

    /// Control Center может снять значок сразу при запуске. Привязка оставляет процесс
    /// живым, а окно даёт пользователю доступ к приложению через Dock.
    private var menuBarInsertion: Binding<Bool> {
        Binding {
            isMenuBarItemInserted
        } set: { isInserted in
            isMenuBarItemInserted = isInserted
            guard !isInserted else { return }
            Task { @MainActor in openLaunchWindow() }
        }
    }

    private func openLaunchWindow() {
        guard !appState.hasOpenWindow else { return }
        let window: AppWindow = AppPreferences().onboardingCompleted ? .main : .onboarding
        openWindow(id: window.rawValue)
    }

    /// Регистрирует окно как открытое и, если это первое открытое окно, переключает
    /// приложение в `.regular` — иначе новое окно не сможет стать активным из Dock.
    private func openedWindow(_ window: AppWindow) {
        appState.windowOpened(window)
        NSApp.setActivationPolicy(.regular)
    }

    /// Регистрирует окно как закрытое и, если открытых окон больше не осталось,
    /// возвращает приложение в `.accessory` — иконка исчезает из Dock и ⌘-Tab.
    ///
    /// Кроме случая, когда идёт сессия обновления: окно Sparkle не проходит через
    /// `AppState.windowOpened` и потому в `hasOpenWindow` не числится. Без этой оговорки
    /// закрытие последнего окна Kekoso во время проверки обновлений гасило бы Dock прямо под
    /// открытым окном Sparkle. Симметричная сторона у апдейтера уже есть —
    /// `UpdatePolicyLogic.shouldRestoreAccessory` не гасит иконку, пока открыто окно
    /// приложения; это — обратная половина той же договорённости. Политику вернёт
    /// `UpdateActivationSequencer.finishUpdateSession()`, когда сессия закончится.
    private func closedWindow(_ window: AppWindow) {
        appState.windowClosed(window)
        guard isMenuBarItemInserted, !appState.hasOpenWindow else { return }
        guard environment.updates?.isUpdateSessionInProgress != true else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    /// Открывает панель выбора файлов для команды меню «Transcribe File…» (R3, ⌘O) — тот же
    /// канал постановки внешних файлов в очередь, что «Открыть с помощью» в Finder
    /// (`AppDelegate.application(_:open:)` → `AppEnvironment.handleOpenedURLs`): панель отдаёт
    /// локальные `file://`-url, а решение, что с ними делать (положить в `pendingFileURLs`,
    /// переключить окно на раздел Transcribe), уже принимает `handleOpenedURLs` и
    /// `MainWindowView.routeToTranscribeIfNeeded` — второй параллельный путь здесь не заводится.
    private func chooseFileForTranscription() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = SupportedMediaTypes.types
        guard panel.runModal() == .OK else { return }
        environment.handleOpenedURLs(panel.urls)
    }
}

/// Резолвит `AppPreferences().appearance` в конкретную `ColorScheme` и держит её живой к
/// смене системной темы — единственный модификатор оформления на сцену (R1, R2), которым
/// красится и главное окно (здесь), и панель записи (`RecordingPanel.swift`).
///
/// `nil` в `preferredColorScheme` не подставляется никогда: на macOS он не вызывает
/// перерисовку окна при смене системной темы (баг с 2023 года, см. `AppearanceLogic`), поэтому
/// ветка «следовать системе» обязана резолвиться в `.dark`/`.light` заранее, а не во время
/// показа. Отсюда и `@State` — конкретное значение нужно не только выставить один раз при
/// создании вью, но и пересчитывать по сигналу.
///
/// Сигналов три, и ни один не заменяет остальные.
///
/// Первые два следят за системной темой. `AppleInterfaceThemeChangedNotification`
/// (`DistributedNotificationCenter`) приходит сразу при переключении темы в System Settings,
/// в том числе пока панель записи висит на экране, а сама она — `.nonactivatingPanel` и
/// никогда не активируется, так что `didBecomeActiveNotification` до неё бы не дошло.
/// `didBecomeActiveNotification` добавлен вторым сигналом для главного окна — тем же приёмом,
/// что уже использует `MainWindowView`, — на случай, если распределённое уведомление не
/// дошло, пока окно было закрыто.
///
/// Третий сигнал — `UserDefaults.didChangeNotification` — следит за самой настройкой.
/// Без него переключатель оформления в Конфигурации не доехал бы до уже открытого окна:
/// значение `AppPreferences().appearance` — не источник истины для SwiftUI, и пока не
/// изменится какой-нибудь `@State` этого модификатора, его `body` не пересчитается. Отсюда и
/// второе состояние: настройка обязана храниться здесь, а не читаться на лету внутри `body`.
/// Панель записи получает это бесплатно — она красится тем же модификатором.
private struct AdaptiveColorSchemeModifier: ViewModifier {
    @State private var systemIsDark = Self.currentSystemIsDark()
    @State private var setting = AppPreferences().appearance

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(AppearanceLogic.scheme(for: setting, systemIsDark: systemIsDark))
            .onReceive(
                DistributedNotificationCenter.default()
                    .publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            ) { _ in
                systemIsDark = Self.currentSystemIsDark()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                systemIsDark = Self.currentSystemIsDark()
                // Настройку перечитываем и здесь: `didChangeNotification` не приходит, когда
                // значение изменил другой процесс (например, `defaults write` из терминала).
                setting = AppPreferences().appearance
            }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                setting = AppPreferences().appearance
            }
    }

    private static func currentSystemIsDark() -> Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

extension View {
    /// Применяет настройку оформления (R1, R2) к корню сцены. Не ставь второй такой модификатор
    /// на ту же сцену параллельной веткой — при конфликте система берёт первый по порядку вью.
    func adaptiveColorScheme() -> some View {
        modifier(AdaptiveColorSchemeModifier())
    }
}

/// Значок показывает состояние обоих видов записи.
private struct MenuBarLabelView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow

    /// Волна из логотипа вместо прежнего SF Symbol `mic` (R7): иконка в строке меню — это
    /// подпись продукта, и микрофон говорил про способ ввода, а не про то, чьё это
    /// приложение. Готовый `NSImage`, а не `Image(_:)`, потому что `MenuBarExtra` иначе
    /// рисует кастомный ассет не того размера — см. `MenuBarIcon`.
    ///
    /// Запасной путь на случай, если ассет почему-то не загрузился: прежний символ. Пустое
    /// место в строке меню означало бы, что приложения нет вовсе, — а оно работает.
    @ViewBuilder
    private var menuBarImage: some View {
        if let icon = MenuBarIcon.image(tint: MenuBarIconLogic.tint(
            for: appState.recordingState,
            isRecordingCall: environment.callRecording?.isRecording ?? false
        )) {
            Image(nsImage: icon)
        } else {
            Image(systemName: "waveform")
        }
    }

    var body: some View {
        menuBarImage
            .accessibilityLabel(MenuBarIconLogic.accessibilityLabel(
                for: appState.recordingState,
                isRecordingCall: environment.callRecording?.isRecording ?? false
            ))
            // Окно может быть закрыто. Запрос хранится в окружении до обработки основным окном.
            .onReceive(environment.$pendingIntegration) { target in
                guard target != nil else { return }
                openWindow(id: AppWindow.main.rawValue)
                NSApp.activate()
            }
            .onReceive(environment.$pendingFileURLs) { urls in
                guard !urls.isEmpty else { return }
                openWindow(id: AppWindow.main.rawValue)
            }
    }
}

/// Содержимое меню, которое открывается из иконки в меню-баре.
///
/// Пункты открывают собственные окна через `openWindow(id:)`, а не `SettingsLink`/
/// `openSettings()`: эти API молча не срабатывают при вызове из `MenuBarExtra`,
/// в том числе на macOS 26 — проверено эмпирически, не документировано.
private struct MenuBarContentView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Остановка записи — первым пунктом и всегда в меню (R10). Постоянный состав меню и
        // неактивная команда вместо спрятанной — прямое требование HIG: иначе человек не
        // узнает, что запись вообще можно остановить отсюда. А узнать это важно: в видах окна
        // `Mini` и `None` кнопок на экране нет вовсе, и меню-бар остаётся единственным
        // способом остановить запись мышью (AC13, AC14).
        Button("Stop Recording") {
            Task { await environment.stopRecording() }
        }
        .disabled(!MenuBarIconLogic.isStopEnabled(for: appState.recordingState))

        // Второй конвейер — своя команда остановки. Общий пункт на оба означал бы, что человек
        // не знает, что именно он останавливает, когда идут и диктовка, и запись созвона.
        Button("Stop Call Recording") {
            environment.callRecording?.stop()
        }
        .disabled(!MenuBarIconLogic.isStopCallEnabled(
            isRecordingCall: environment.callRecording?.isRecording ?? false
        ))

        Divider()

        DictationModesMenu(modes: environment.dictationModes, select: environment.selectDictationMode)

        Button("Open Kekoso") {
            openWindow(id: AppWindow.main.rawValue)
        }

        Button("Settings…") {
            openWindow(id: AppWindow.main.rawValue)
        }

        // Проверка обновлений по требованию (R5). Меню собирается заново при каждом
        // открытии, поэтому `canCheckForUpdates` достаточно прочитать здесь: пока идёт
        // предыдущая проверка или установка — пункт задизейблен, как и когда апдейтера
        // нет вовсе (мягкое отсутствие, см. `AppEnvironment.updates`).
        Button("Check for Updates…") {
            environment.updates?.checkForUpdates()
        }
        .disabled(environment.updates?.canCheckForUpdates != true)

        Divider()

        Button("Quit Kekoso") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

#Preview("MenuBarContentView") {
    let appState = AppState()
    return MenuBarContentView()
        .environmentObject(appState)
        .environmentObject(AppEnvironment(appState: appState))
}

/// Сборка содержимого главного окна.
private struct MainWindowContentView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MainWindowView(
            modelStore: environment.modelStore,
            vocabularyStore: environment.vocabularyStore,
            onVocabularyChanged: environment.reloadVocabulary,
            transcriptionQueue: environment.transcriptionQueue,
            callRecordingCoordinator: environment.callRecording,
            transcriptStore: environment.fileTranscriptStore,
            makeMCPView: environment.makeMCPView,
            makeModesView: {
                DictationModesView(
                    modes: environment.dictationModes, rewriter: environment.dictationRewriter,
                    monitorShortcuts: environment.setShortcutRecording
                )
            },
            integrationsSection: environment.integrationsSection,
            onHotkeyChanged: environment.reconfigureHotkey,
            onRecordingShortcutChanged: environment.setShortcutRecording,
            onWatchedFolderChanged: environment.reconfigureFolderWatch,
            availableDevices: environment.availableInputDevices,
            currentDevice: environment.currentInputDevice,
            selectDevice: environment.selectInputDevice,
            switchModel: environment.switchModel,
            isRecording: { environment.appState.recordingState != .idle },
            hasPreparedModel: environment.hasPreparedModel,
            deviceListChanges: { environment.capture.deviceListChanges },
            updates: { environment.updates },
            loginItem: environment.loginItem,
            sounds: environment.sounds,
            onHistoryRetentionChanged: environment.pruneHistory,
            onPreviewRecordingMascot: { environment.callRecordingMascot.preview() },
            pendingFileURLs: environment.pendingFileURLs,
            onPendingFileURLsConsumed: environment.clearPendingFileURLs
        )
        // Ширина фиксированная, высота свободна от 560 и до размера экрана: разделы —
        // это колонки постоянной ширины, лишние пиксели по горизонтали им некуда деть.
        .frame(minWidth: 900, maxWidth: 900, minHeight: 560, maxHeight: .infinity)
    }
}

#Preview("MainWindowContentView") {
    MainWindowContentView()
        .environmentObject(AppState())
}

/// Гейт онбординга по системным требованиям. На неподдерживаемом железе/ОС показывает
/// понятное объяснение вместо шагов онбординга — не пустое окно и не падение
/// (см. `SystemRequirements`). На поддерживаемой конфигурации показывает плейсхолдер:
/// сам флоу онбординга — предмет последующих задач.
private struct OnboardingGateContentView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    private let support = SystemRequirements.currentSupport()

    var body: some View {
        Group {
            if let explanation = support.userExplanation {
                UnsupportedSystemView(explanation: explanation)
                    .frame(minWidth: 480, minHeight: 320)
            } else {
                OnboardingContainerView(
                    modelStore: environment.modelStore,
                    capture: environment.capture,
                    runTrial: environment.runShortcutTrial
                ) {
                    openWindow(id: AppWindow.main.rawValue)
                    dismiss()
                }
            }
        }
    }
}

#Preview("OnboardingGateContentView") {
    OnboardingGateContentView()
        .environmentObject(AppState())
}

/// Экран для компьютера, который Kekoso не поддерживает: объясняет причину и что делать,
/// вместо того чтобы показать пустое окно или упасть при первом обращении к Neural Engine.
private struct UnsupportedSystemView: View {
    let explanation: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .imageScale(.large)
                .foregroundStyle(KekosoTheme.warning)
            Text(explanation)
                .foregroundStyle(KekosoTheme.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KekosoTheme.windowBackground)
    }
}

#Preview("UnsupportedSystemView") {
    UnsupportedSystemView(
        explanation: "Kekoso needs an Apple Silicon Mac (M1 or newer) to run its on-device "
            + "speech recognition. This computer isn't supported, so the app can't start."
    )
}
