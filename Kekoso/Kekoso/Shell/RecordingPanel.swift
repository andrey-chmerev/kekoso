//
//  RecordingPanel.swift
//  Kekoso
//

import AppKit
import Combine
import Foundation
import SwiftUI

/// Чью запись показывает панель.
///
/// Панель одна на приложение, а конвейеров записи два — диктовка и созвон, — и они идут
/// независимо друг от друга (R13). Различать их обязательно: у каждого свой уровень сигнала для
/// волны и своё сочетание клавиш в подсказке, и показать созвону хоткей диктовки значило бы
/// научить человека жать не то.
/// `nonisolated`, потому что о нём спрашивает чистая логика (`RecordingPanelLogic`), а она
/// живёт вне главного актора — как и всё, что проверяется тестами без рендера.
nonisolated enum RecordingPanelSource: Equatable {
    case dictation
    case call
}

/// Что показывает панель прямо сейчас.
enum RecordingPanelPhase: Equatable {
    /// Захват поднимается, первый буфер сигнала ещё не пришёл (R14). На Bluetooth-гарнитурах
    /// это занимает 2–3.5 с — вместо мгновенного (и лживого) старта записи панель честно
    /// показывает подключение.
    case connecting

    /// Идёт запись: волна и подсказки.
    case recording

    /// Запись остановлена, идёт распознавание.
    case processing
}

/// Чистое правило показа фазы `.connecting`.
///
/// Вынесено из вью отдельно, потому что это единственное неочевидное решение всей фазы:
/// на Bluetooth подъём захвата растягивается на секунды и индикатор должен появиться сразу
/// (AC15), а на встроенном микрофоне тот же подъём укладывается в десятки миллисекунд —
/// и если показывать индикатор без задержки, он будет мелькать при каждом нажатии хоткея
/// (AC16, решение DEC-R5: честная индикация вместо прогрева микрофона, который держал бы
/// индикатор приватности зажжённым).
nonisolated enum RecordingPanelLogic {
    /// Индикатор и подпись «подключаюсь…» не показываются раньше этой задержки от входа
    /// в фазу — быстрый подъём встроенного микрофона обычно укладывается в неё целиком.
    static let connectingRevealDelay: TimeInterval = 0.15

    /// Пора ли показать индикатор «подключаюсь…» спустя `elapsed` секунд после входа в фазу.
    static func shouldRevealConnecting(elapsed: TimeInterval) -> Bool {
        elapsed >= connectingRevealDelay
    }

    /// Подложка панели: `.material` по умолчанию — панель висит поверх ЧУЖОГО окна, и сквозь
    /// материал должно быть видно, куда вставится текст. При включённой системной настройке
    /// Reduce Transparency — `.opaque`: AC11 требует непрозрачной поверхности, а материал по
    /// определению полупрозрачен (REV-2). Решение — простое перечисление, а не `ShapeStyle`,
    /// чтобы проверяться тестом без рендера SwiftUI.
    enum PanelSurface: Equatable {
        case material
        case opaque
    }

    static func panelSurface(reduceTransparency: Bool) -> PanelSurface {
        reduceTransparency ? .opaque : .material
    }
}

/// Модель панели записи.
///
/// Фаза лежит в `@Published`, а уровень сигнала — нет, и это разные вещи намеренно.
/// Фаза меняется дважды за диктовку, уровень — десятки раз в секунду: будь он
/// `@Published`, каждое изменение гоняло бы граф SwiftUI целиком. Уровень читается
/// замыканием прямо в момент отрисовки кадра.
@MainActor
final class RecordingPanelModel: ObservableObject {
    /// Текущая фаза.
    @Published var phase: RecordingPanelPhase = .recording {
        didSet {
            guard phase != oldValue, phase == .connecting else { return }
            connectingEnteredAt = Date()
        }
    }

    /// Момент входа в фазу `.connecting` — от него вью отсчитывает `connectingRevealDelay`,
    /// чтобы решить, пора ли показывать индикатор (AC16). `nil`, пока фаза ни разу не была
    /// `.connecting`.
    private(set) var connectingEnteredAt: Date?

    /// Назначение Toggle Recording — для подсказки `KeycapView` в мокап-строке панели (REV-3,
    /// R9). `ShortcutTrigger?`, а не `keyCode: Int`: раздел «Keyboard Shortcuts» назначает
    /// действия любой из трёх форм триггера (одиночный модификатор, сочетание, кнопка мыши),
    /// а не только одиночную клавишу, и `nil` — законное «слот не назначен» (см.
    /// `ShortcutBindings`), а не магический keyCode-заглушка. `@Published`, а не параметр вью
    /// со значением по умолчанию: дефолт параметра вычисляется ровно один раз, при единственном
    /// создании `RecordingPanelView` в `RecordingPanel.init`, и после смены назначения в
    /// настройках навсегда застревал бы на старом значении. Модель же живёт и переиспользуется
    /// всё время работы приложения, и `RecordingPanel.show()` перечитывает `AppPreferences` при
    /// каждом показе — ровно тогда, когда это дёшево, а не в горячем пути `body`, который
    /// перерисовывается каждый кадр через `TimelineView`.
    @Published var toggleTrigger: ShortcutTrigger?
    var dictationAction: () -> ShortcutAction? = { nil }

    /// Назначение Cancel Recording — та же логика перечитывания, что у `toggleTrigger`, но для
    /// подсказки рядом с кнопкой `Cancel` (R9). Раньше эта подсказка рисовала жёстко `esc`;
    /// теперь Escape — это лишь дефолт чистой установки (`ShortcutBindings.default`), а не
    /// гарантия, и человек волен переназначить или очистить слот в настройках.
    @Published var cancelTrigger: ShortcutTrigger?

    /// Хранилище настроек — инжектируется, чтобы тесты работали на отдельном
    /// `UserDefaults(suiteName:)`, а не на `.standard`. Это не педантизм: тестовая цель
    /// хостится в самом приложении, поэтому `.standard` в тестах — тот же домен, что у
    /// установленного Kekoso, и упавший на полпути прогон оставил бы разработчику
    /// подменённый хоткей. Остальные типы проекта инжектируют настройки по той же причине.
    private let preferences: AppPreferences

    /// Ненавязчивое уведомление под волной (REV-2) — подпись, не алерт: например, что запись
    /// идёт не с того устройства, что было выбрано (AC4), или что оно поменялось посреди записи
    /// (AC6). `@Published`, а не замыкание вроде `levelProvider`: меняется редко (максимум раз
    /// за сессию), в отличие от уровня сигнала, который гонял бы граф SwiftUI будь он таким же.
    @Published var notice: String?
    @Published var dictationProfile: DictationProfileLabel?
    @Published var feedback: DictationFeedback = .listening

    /// Вид окна записи, выбранный человеком (R1). `@Published`, потому что вью ветвится по
    /// нему целиком: классическая строка и пилюля — разные композиции, а не разные отступы.
    ///
    /// Перечитывается из `AppPreferences` при каждом показе панели (`RecordingPanel.show()`),
    /// как и хоткей: показ — редкое событие, а `body` крутится каждый кадр через
    /// `TimelineView`. Смена вида посреди записи поэтому применяется со следующей записи —
    /// уже показанная панель доигрывает в прежнем виде (AC16).
    @Published var style: RecordingWindowStyle

    /// Чья запись показывается. `@Published`, потому что от него зависит и подсказка клавиши,
    /// и то, чей уровень рисует волна.
    @Published var source: RecordingPanelSource = .dictation

    /// Провайдер уровня сигнала диктовки в диапазоне 0...1.
    private let dictationLevelProvider: () -> Float

    /// Провайдер уровня записи созвона — ставится на время её показа.
    ///
    /// Отдельным свойством, а не подменой общего: панель возвращается к диктовке при следующем
    /// же её показе, и восстанавливать затёртое значение руками означало бы однажды забыть.
    var callLevelProvider: (() -> Float)?

    /// Уровень сигнала того конвейера, чью запись панель показывает.
    var levelProvider: () -> Float {
        guard source == .call, let callLevelProvider else { return dictationLevelProvider }
        return callLevelProvider
    }

    /// Нажата кнопка остановки.
    var onStop: (() -> Void)?

    /// Нажата отмена.
    var onCancel: (() -> Void)?

    init(levelProvider: @escaping () -> Float, preferences: AppPreferences = AppPreferences()) {
        self.preferences = preferences
        self.toggleTrigger = preferences.shortcuts.bindings[.toggleRecording]
        self.cancelTrigger = preferences.shortcuts.bindings[.cancelRecording]
        self.style = preferences.recordingWindow
        self.dictationLevelProvider = levelProvider
    }

    /// Перечитывает назначения Toggle/Cancel и вид окна из настроек. Зовётся при показе панели,
    /// а не в теле вью: показ — редкое событие (по разу на диктовку), а `body` крутится каждый
    /// кадр через `TimelineView`, и чтение `UserDefaults` там было бы в горячем пути.
    /// Настройка оформления на момент показа — для `NSAppearance` окна панели.
    private(set) var appearanceSetting: AppearanceSetting = .system

    /// Схема, в которой рисуется содержимое панели, — резолвится здесь из настройки и
    /// системной темы, а не читается из окружения SwiftUI: `preferredColorScheme` корня
    /// `NSHostingView` до окружения панели не доходит, а стекло подложки на macOS 26 и вовсе
    /// подменяет схему содержимого по яркости фона. Явное значение перекрывает и то, и другое.
    @Published var colorScheme: ColorScheme = .light

    func refreshSettings() {
        // Подсказка показывает сочетание того действия, которое панель сейчас представляет:
        // запись созвона останавливается своим хоткеем, а не хоткеем диктовки.
        let action: ShortcutAction
        if source == .call {
            action = .callRecording
        } else if case .profile(let id) = dictationAction() {
            action = .profile(id)
        } else {
            action = .toggleRecording
        }
        toggleTrigger = preferences.shortcuts.bindings[action]
        cancelTrigger = preferences.shortcuts.bindings[.cancelRecording]
        style = preferences.recordingWindow
        appearanceSetting = preferences.appearance
        colorScheme = AppearanceLogic.scheme(
            for: appearanceSetting,
            systemIsDark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        )
    }
}

/// Плавающая панель записи поверх всех окон — без увода фокуса из активного приложения.
///
/// Четыре настройки здесь неочевидны, и каждая ломает панель по-своему:
///
/// - **`.nonactivatingPanel` обязателен именно в `styleMask`.** Переопределения
///   `canBecomeKey` самого по себе недостаточно: без этого флага показ панели активирует
///   приложение, и курсор в чужом текстовом поле теряется — то есть ломается ровно то,
///   ради чего панель существует (R11, AC10).
/// - **Показ через `orderFrontRegardless()`, а не `makeKeyAndOrderFront()`.** Второй метод
///   уводит фокус по определению.
/// - **`hidesOnDeactivate = false`.** Типовые руководства советуют обратное, но здесь это
///   диагноз: пока пользователь диктует в чужом окне, наше приложение неактивно по
///   определению, и `true` убрал бы панель ровно в тот момент, когда она нужна.
/// - **`isReleasedWhenClosed = false`.** Иначе закрытая панель освобождается, а следующее
///   открытие обращается к освобождённому объекту.
///
/// Скругления и фон рисует SwiftUI внутри полностью прозрачного окна: `cornerRadius` на слое
/// `NSWindow` корректно не работает.
@MainActor
final class RecordingPanel {
    /// Размер классической панели в точках — для превью и тестов, которым нужен размер без
    /// выбранного вида. Не собственный литерал, а тот же источник, из которого размер берёт
    /// живой показ: две копии одного числа однажды разъедутся, и превью тихо перестанет
    /// показывать то, что видит человек.
    static let panelSize = RecordingWindowLogic.panelSize(for: .classic)

    /// Отступ от нижнего края видимой области экрана.
    static let bottomInset: CGFloat = 120

    let model: RecordingPanelModel
    private(set) var panel: NSPanel

    /// Куда девать ненавязчивое уведомление, когда показать его в панели негде — в видах
    /// `mini` и `none` (см. `RecordingWindowLogic.noticeRoute(for:)`). Замыкание, а не прямое
    /// обращение к `UNUserNotificationCenter`: панель — слой оболочки, уведомления — слой
    /// инфраструктуры, и связывает их `AppEnvironment`, как и всё остальное в проекте.
    ///
    /// `nil` — уведомление в таком виде окна просто теряется; это осознанная деградация для
    /// превью и тестов, а не рабочий путь.
    var externalNotice: ((String) -> Void)?
    private var dismissal: Task<Void, Never>?

    init(model: RecordingPanelModel) {
        self.model = model
        self.panel = Self.makePanel()
        // `.adaptiveColorScheme()` — единственный модификатор оформления на эту сцену (R1, R2);
        // определён в `KekosoApp.swift`, где красит главное окно тем же способом.
        let content = RecordingPanelView(model: model).adaptiveColorScheme().appLanguage()
        let host = NSHostingView(rootView: content)
        // Многострочное предупреждение не должно задавать окну минимальную высоту всего экрана.
        host.sizingOptions = []
        panel.contentView = host
    }

    /// Создаёт и настраивает окно панели. Отдельным статическим методом, чтобы конфигурация
    /// проверялась тестами на созданном объекте, без показа на экране.
    static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Тень окна вокруг полупрозрачного содержимого ложится тёмной каймой по контуру
        // пилюли — на macOS 26 глубину даёт само стекло (`glassEffect`), и тень окна лишняя.
        // На старых системах материал без тени сливается со светлым чужим окном — там она нужна.
        if #available(macOS 26.0, *) {
            panel.hasShadow = false
        } else {
            panel.hasShadow = true
        }
        panel.isMovableByWindowBackground = false
        panel.animationBehavior = .utilityWindow
        return panel
    }

    /// Показывает панель диктовки, не забирая фокус у активного приложения.
    ///
    /// Вход в `.connecting` сбрасывает прежнее `notice` (REV-2) — это начало новой записи, и
    /// уведомление от предыдущей сессии (скажем, о подмене устройства) не должно пережить её
    /// и всплыть в чужом контексте.
    func show(phase: RecordingPanelPhase = .recording) {
        present(phase: phase, source: .dictation)
    }

    /// Показывает панель для записи созвона: своя волна, своё сочетание клавиш.
    ///
    /// Отдельный вход, а не параметр у `show(phase:)`: диктовка зовёт панель из своего
    /// конвейера и вопроса «чья это запись» не имеет вовсе.
    func showCall(phase: RecordingPanelPhase, level: @escaping () -> Float) {
        model.callLevelProvider = level
        present(phase: phase, source: .call)
    }

    /// Общее тело показа. Источник выставляется здесь и **на каждом** показе: панель одна, а
    /// конвейера два, и диктовка, начатая после созвона, обязана вернуть себе и волну, и
    /// подсказку клавиши.
    private func present(phase: RecordingPanelPhase, source: RecordingPanelSource) {
        cancelDismissal()
        if source == .call { model.dictationProfile = nil }
        model.feedback = phase == .processing ? .transcribing : .listening
        if phase == .connecting {
            model.notice = nil
        }
        model.source = source
        // Перечитано здесь, а не взято из дефолта параметра вью (REV-3): показ панели — редкое
        // событие (по разу на диктовку), а не кадр анимации, так что чтение `UserDefaults`
        // здесь не в горячем пути и гарантирует актуальный хоткей после смены в Configuration
        // без перезапуска приложения.
        model.refreshSettings()
        model.phase = phase
        // Светлота окна — на каждом показе, по той же схеме, что и содержимое
        // (`model.colorScheme`): стекло подложки красится AppKit-ом и `preferredColorScheme`
        // корня не видит, а настройку человек меняет между записями.
        panel.appearance = NSAppearance(named: model.colorScheme == .dark ? .darkAqua : .aqua)
        reposition()

        // `.none` (R5, AC7): окно не показывается ни в одной фазе. Проверка стоит после
        // `refreshSettings()` намеренно — вид мог смениться с прошлой записи, и решение
        // принимается по свежей настройке, а не по той, с которой панель создавали.
        guard RecordingWindowLogic.showsPanel(model.style) else {
            panel.orderOut(nil)
            return
        }

        panel.orderFrontRegardless()
    }

    func setDictationProfile(_ profile: DictationProfileLabel?) {
        model.dictationProfile = profile
    }

    func updateDictation(_ feedback: DictationFeedback) {
        guard model.source == .dictation else { return }
        model.feedback = feedback
    }

    /// Отпускаем хоткей сразу. Следующая диктовка или созвон отменят исчезновение старого окна.
    func finishDictation(pasted: Bool, rewrite: RewriteTrace?) {
        guard model.source == .dictation else { return }
        guard model.style == .classic else {
            hide()
            return
        }
        cancelDismissal()
        model.feedback = .finished(pasted: pasted, rewrite: rewrite)
        panel.ignoresMouseEvents = true
        let delay = pasted && rewrite?.succeeded != false ? 1_200 : 2_400
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func cancelDismissal() {
        dismissal?.cancel()
        dismissal = nil
        panel.ignoresMouseEvents = false
    }

    /// Убирает панель с экрана. Окно при этом живёт — повторный показ переиспользует его.
    func hide() {
        cancelDismissal()
        panel.orderOut(nil)
        model.dictationProfile = nil
    }

    /// Переводит панель в фазу обработки.
    func showProcessing() {
        model.feedback = .transcribing
        model.phase = .processing
        if model.notice != nil { resizeForNotice() }
    }

    /// Показывает ненавязчивое уведомление, не меняя фазу (REV-2). См.
    /// `RecordingPanelPresenting.showNotice(_:)`.
    ///
    /// Куда именно оно попадёт, решает вид окна: в классическом — подписью под волной, в
    /// `mini` и `none` показать его негде (пилюля состоит из одной волны, панели нет вовсе), и
    /// текст уходит наружу системным уведомлением. Молча ронять его нельзя: это единственный
    /// способ узнать, что запись идёт не с того микрофона (AC8).
    func showNotice(_ text: String) {
        switch RecordingWindowLogic.noticeRoute(for: model.style) {
        case .inPanel:
            model.notice = text
            resizeForNotice()
        case .systemNotification:
            externalNotice?(text)
        }
    }

    private var currentSize: CGSize {
        var size = RecordingWindowLogic.panelSize(for: model.style)
        if model.style == .classic, model.phase == .recording, model.notice != nil {
            size.height += 52
        }
        return size
    }

    private func resizeForNotice() {
        guard panel.frame.size != currentSize else { return }
        panel.setFrame(NSRect(origin: panel.frame.origin, size: currentSize), display: false)
    }

    /// Ставит панель по центру внизу того экрана, где сейчас курсор, размером под выбранный
    /// вид окна.
    ///
    /// Размер выставляется здесь, до `orderFrontRegardless()`, а не после: иначе окно на кадр
    /// мигнёт прежней геометрией — при переключении с классики на пилюлю это видно.
    private func reposition() {
        let size = currentSize
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouseLocation) } ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else { return }

        let origin = NSPoint(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.minY + Self.bottomInset
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }
}
