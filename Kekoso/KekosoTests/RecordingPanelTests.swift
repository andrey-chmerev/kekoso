//
//  RecordingPanelTests.swift
//  KekosoTests
//

import AppKit
import Foundation
import Testing
@testable import Kekoso

/// Тесты конфигурации плавающей панели записи. Проверяются на созданном объекте, без показа
/// на экране: каждая из этих настроек ломает панель по-своему и молча — активацией
/// приложения, исчезновением панели в момент диктовки или обращением к освобождённому окну.
/// Что панель действительно не уводит фокус поверх фуллскрин-приложения, проверяется вручную
/// (plan.md, задача 20, пункт Manual).
@MainActor
@Suite("Панель записи (RecordingPanel)")
struct RecordingPanelTests {
    @Test(".nonactivatingPanel стоит в styleMask — иначе показ панели уводит фокус")
    func styleMaskIsNonActivating() {
        let panel = RecordingPanel.makePanel()

        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.fullSizeContentView))
    }

    @Test("панель не становится ключевым окном")
    func panelDoesNotBecomeKey() {
        let panel = RecordingPanel.makePanel()

        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
    }

    @Test("панель висит поверх обычных окон")
    func panelFloatsAboveOtherWindows() {
        let panel = RecordingPanel.makePanel()

        #expect(panel.level == .floating)
    }

    @Test("панель видна на всех Spaces и поверх фуллскрин-приложений")
    func panelJoinsAllSpaces() {
        let panel = RecordingPanel.makePanel()

        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test("панель не прячется при деактивации приложения — во время диктовки оно неактивно")
    func panelSurvivesDeactivation() {
        let panel = RecordingPanel.makePanel()

        #expect(!panel.hidesOnDeactivate)
    }

    @Test("закрытие не освобождает окно — иначе повторное открытие обращается к мёртвому объекту")
    func panelIsNotReleasedWhenClosed() {
        let panel = RecordingPanel.makePanel()

        #expect(!panel.isReleasedWhenClosed)
    }

    @Test("окно прозрачно — скругления и фон рисует SwiftUI, а не слой NSWindow")
    func panelIsTransparent() {
        let panel = RecordingPanel.makePanel()

        #expect(!panel.isOpaque)
        #expect(panel.backgroundColor == .clear)
    }

    @Test("повторные показ и скрытие не роняют панель и переиспользуют одно окно")
    func repeatedShowAndHideReusesTheSameWindow() {
        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }))
        let window = panel.panel

        panel.show()
        panel.hide()
        panel.show()
        panel.hide()

        #expect(panel.panel === window)
    }

    @Test("панель открывается в фазе записи, а обработка переключается отдельно")
    func phaseSwitchesToProcessing() {
        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }))

        panel.show()
        #expect(panel.model.phase == .recording)

        panel.showProcessing()
        #expect(panel.model.phase == .processing)

        panel.hide()
    }

    @Test("уровень читается замыканием на каждый запрос, а не публикуется")
    func levelIsPolledThroughTheProvider() {
        var currentLevel: Float = 0
        let model = RecordingPanelModel(levelProvider: { currentLevel })

        #expect(model.levelProvider() == 0)
        currentLevel = 0.75
        #expect(model.levelProvider() == 0.75)
    }

    @Test("вход в фазу .connecting запоминает момент входа в модели (R14)")
    func enteringConnectingRecordsTheEntryMoment() throws {
        let model = RecordingPanelModel(levelProvider: { 0 })
        #expect(model.connectingEnteredAt == nil)

        let before = Date()
        model.phase = .connecting
        let after = Date()

        let entered = try #require(model.connectingEnteredAt)
        #expect(entered >= before && entered <= after)
    }

    @Test("повторное присвоение той же фазы .connecting не переставляет момент входа")
    func reassigningTheSamePhaseDoesNotResetTheEntryMoment() {
        let model = RecordingPanelModel(levelProvider: { 0 })
        model.phase = .connecting
        let firstEntry = model.connectingEnteredAt

        model.phase = .connecting

        #expect(model.connectingEnteredAt == firstEntry)
    }

    // MARK: Правило показа фазы .connecting (RecordingPanelLogic, AC15, AC16, DEC-R5)
    //
    // Правило вынесено в чистую функцию именно для того, чтобы его можно было проверить
    // без панели, без экрана и без реального Bluetooth-микрофона.

    @Test("задержка показа — 150 мс, чтобы встроенный микрофон не мигал индикатором (AC16)")
    func revealDelayIsOneHundredFiftyMilliseconds() {
        #expect(RecordingPanelLogic.connectingRevealDelay == 0.15)
    }

    @Test("до истечения задержки индикатор не показывается")
    func indicatorIsHiddenBeforeTheDelay() {
        #expect(!RecordingPanelLogic.shouldRevealConnecting(elapsed: 0))
        #expect(!RecordingPanelLogic.shouldRevealConnecting(elapsed: 0.05))
        #expect(!RecordingPanelLogic.shouldRevealConnecting(elapsed: 0.149))
    }

    @Test("по истечении задержки индикатор показывается — важно для Bluetooth, где подъём занимает секунды (AC15)")
    func indicatorIsRevealedAtAndAfterTheDelay() {
        #expect(RecordingPanelLogic.shouldRevealConnecting(elapsed: 0.15))
        #expect(RecordingPanelLogic.shouldRevealConnecting(elapsed: 1))
        #expect(RecordingPanelLogic.shouldRevealConnecting(elapsed: 3.5))
    }

    // MARK: - Ненавязчивое уведомление под волной (RecordingPanelModel.notice, REV-2)

    @Test("уведомление в модели по умолчанию отсутствует и может быть установлено")
    func noticeIsNilByDefaultAndSettable() {
        let model = RecordingPanelModel(levelProvider: { 0 })
        #expect(model.notice == nil)

        model.notice = "Your selected microphone isn’t available — recording on MacBook Pro Microphone instead."

        #expect(model.notice != nil)
    }

    /// Вид окна задаётся явно, а не берётся из настроек машины: в видах `mini` и `none`
    /// подписи под волной не существует, и `showNotice` уводит текст в системное уведомление
    /// (`RecordingWindowLogic.noticeRoute`). Пока стиль читался из `.standard`, эти два теста
    /// падали у любого, кто выбрал себе не классический вид окна, — то есть проверяли
    /// настройки разработчика, а не поведение панели.
    @Test("showNotice выставляет уведомление в модели, не трогая текущую фазу")
    func showNoticeSetsModelNoticeWithoutChangingPhase() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .classic

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
        panel.show(phase: .recording)

        panel.showNotice("Your microphone changed — now recording on AirPods Pro.")

        #expect(panel.model.notice == "Your microphone changed — now recording on AirPods Pro.")
        #expect(panel.model.phase == .recording)
    }

    @Test("вход в фазу .connecting сбрасывает уведомление предыдущей записи")
    func enteringConnectingClearsAStaleNotice() {
        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }))
        panel.show(phase: .recording)
        panel.showNotice("stale notice from a previous recording")

        panel.show(phase: .connecting)

        #expect(panel.model.notice == nil)
    }

    @Test("вход в фазу .recording не трогает уже выставленное уведомление той же записи")
    func enteringRecordingDoesNotClearANoticeFromTheSameRecording() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .classic

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
        panel.show(phase: .connecting)
        panel.showNotice("Your selected microphone isn’t available — recording on the built-in mic instead.")

        panel.show(phase: .recording)

        #expect(panel.model.notice != nil)
    }

    // MARK: - Подсказки назначений Toggle/Cancel перечитываются при каждом показе (REV-3, R9)
    //
    // `RecordingPanel` создаётся один раз за всё время работы приложения, поэтому дефолт
    // параметра вью, вычисленный на создании, навсегда застревал бы на назначении, которое
    // было на момент запуска. `model.toggleTrigger`/`model.cancelTrigger` обязаны обновляться
    // из `AppPreferences` при каждом `show()` — без этого панель показывает подсказку, которая
    // уже не работает.
    //
    // `AppPreferences()` внутри `RecordingPanel.show()` жёстко работает поверх `.standard` —
    // единственного `UserDefaults`, который она умеет читать без инъекции (см. пояснение в
    // `AppEnvironmentTests`), поэтому тесты ниже используют отдельное хранилище через
    // `makePreferences()`, не засоряя настройки разработчика.

    /// Отдельное хранилище настроек на каждый тест.
    ///
    /// Не `.standard` намеренно: тестовая цель хостится в самом приложении, поэтому
    /// `.standard` в тестах — тот же домен, что у установленного Kekoso. Прогон, упавший
    /// между подменой и восстановлением значения (краш, таймаут, прерывание в Xcode),
    /// оставил бы разработчику подменённые назначения. Тот же приём используют
    /// `AppPreferencesTests`, `ConfigurationViewModelTests` и `OnboardingFlowTests`.
    private func makePreferences() -> (AppPreferences, () -> Void) {
        let suiteName = "RecordingPanelTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:) для теста")
            return (AppPreferences(), {})
        }
        return (AppPreferences(defaults: defaults), { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test("show() перечитывает назначения Toggle/Cancel из настроек и кладёт их в модель")
    func showRefreshesTriggersFromPreferences() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }

        let model = RecordingPanelModel(levelProvider: { 0 }, preferences: preferences)
        let panel = RecordingPanel(model: model)
        let changedToggle = ShortcutTrigger.modifier(keyCode: HotkeyKeyCode.rightOption)
        let changedCancel = ShortcutTrigger.combination(keyCode: HotkeyKeyCode.escape, modifiers: 0x100000)
        preferences.shortcuts = ShortcutBindings(bindings: [
            .toggleRecording: changedToggle,
            .cancelRecording: changedCancel
        ])

        panel.show()

        #expect(panel.model.toggleTrigger == changedToggle)
        #expect(panel.model.cancelTrigger == changedCancel)
    }

    @Test("смена назначения между показами доезжает до следующего показа без перезапуска (REV-3)")
    func triggerChangeBetweenShowsReachesTheNextShow() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }

        let model = RecordingPanelModel(levelProvider: { 0 }, preferences: preferences)
        let panel = RecordingPanel(model: model)

        panel.show()
        let toggleAtFirstShow = panel.model.toggleTrigger

        let changedToggle = ShortcutTrigger.modifier(keyCode: HotkeyKeyCode.rightOption)
        preferences.shortcuts = ShortcutBindings(bindings: [.toggleRecording: changedToggle])
        panel.show()

        #expect(panel.model.toggleTrigger == changedToggle)
        #expect(panel.model.toggleTrigger != toggleAtFirstShow)
    }

    @Test("пустое назначение Toggle/Cancel отражается в модели как nil, а не как заглушка (R9)")
    func missingBindingsAreNilInTheModel() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.shortcuts = ShortcutBindings(bindings: [:])

        let model = RecordingPanelModel(levelProvider: { 0 }, preferences: preferences)

        #expect(model.toggleTrigger == nil)
        #expect(model.cancelTrigger == nil)
    }

    // MARK: - Подложка панели и Reduce Transparency (RecordingPanelLogic.panelSurface, REV-2)
    //
    // Правило вынесено в чистую функцию, чтобы проверяться без рендера SwiftUI, тем же
    // приёмом, что и `shouldRevealConnecting` выше.

    @Test("подложка — материал, когда Reduce Transparency выключена")
    func panelSurfaceIsMaterialWithoutReduceTransparency() {
        #expect(RecordingPanelLogic.panelSurface(reduceTransparency: false) == .material)
    }

    @Test("подложка — непрозрачная, когда Reduce Transparency включена (AC11)")
    func panelSurfaceIsOpaqueWithReduceTransparency() {
        #expect(RecordingPanelLogic.panelSurface(reduceTransparency: true) == .opaque)
    }

    // MARK: - Вид окна записи (R1, R5, R12)

    /// AC7: `None` означает «поверх чужих окон не появляется ничего» — окно не должно попадать
    /// на экран ни в одной фазе. Проверяется `isVisible`, а не факт вызова: именно видимость
    /// человек и увидел бы.
    @Test("в виде None панель не показывается ни в одной фазе")
    func nonePanelNeverBecomesVisible() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .none

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))

        panel.show(phase: .connecting)
        #expect(!panel.panel.isVisible)

        panel.show(phase: .recording)
        #expect(!panel.panel.isVisible)

        panel.showProcessing()
        #expect(!panel.panel.isVisible)

        panel.hide()
    }

    @Test("в классическом виде панель показывается и держит прежний размер")
    func classicPanelIsVisibleWithItsOwnSize() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .classic

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
        panel.show()
        defer { panel.hide() }

        #expect(panel.panel.isVisible)
        #expect(panel.panel.frame.size == RecordingWindowLogic.panelSize(for: .classic))
    }

    /// AC4: пилюля — это другое окно по размеру, а не та же панель с другим содержимым.
    @Test("в виде Mini окно принимает размер пилюли")
    func miniPanelTakesThePillSize() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .mini

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
        panel.show()
        defer { panel.hide() }

        #expect(panel.panel.isVisible)
        #expect(panel.panel.frame.size == RecordingWindowLogic.panelSize(for: .mini))
        #expect(panel.model.style == .mini)
    }

    /// Promo — окно шире пилюли Mini (иконка и подпись), но той же высоты и с тем же составом
    /// фаз: это тот же класс окна, а не третья панель.
    @Test("в виде Promo окно принимает размер промо-пилюли")
    func promoPanelTakesThePromoPillSize() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .promo

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
        panel.show()
        defer { panel.hide() }

        #expect(panel.panel.isVisible)
        #expect(panel.panel.frame.size == RecordingWindowLogic.panelSize(for: .promo))
        #expect(panel.model.style == .promo)
    }

    /// AC16: настройку перечитывает `show()`, поэтому смена вида посреди сессии не трогает уже
    /// показанную панель, а применяется со следующей записи.
    @Test("смена вида между показами доезжает до следующего показа")
    func styleChangeBetweenShowsReachesTheNextShow() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .classic

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
        panel.show()
        let sizeAtFirstShow = panel.panel.frame.size

        preferences.recordingWindow = .mini
        #expect(panel.panel.frame.size == sizeAtFirstShow, "уже показанная панель не переодевается на лету")

        panel.show()
        defer { panel.hide() }

        #expect(panel.panel.frame.size == RecordingWindowLogic.panelSize(for: .mini))
    }

    /// AC8: там, где панель текста не показывает, уведомление обязано уйти наружу — иначе оно
    /// потеряется молча вместе с подписью под волной.
    @Test("в видах без текста уведомление уходит наружу, а не в модель")
    func noticeLeavesThePanelWhenThereIsNoTextToShow() {
        for style in [RecordingWindowStyle.mini, .promo, .none] {
            var (preferences, cleanUp) = makePreferences()
            defer { cleanUp() }
            preferences.recordingWindow = style

            let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
            var delivered: [String] = []
            panel.externalNotice = { delivered.append($0) }
            panel.show()
            defer { panel.hide() }

            panel.showNotice("Recording on MacBook Pro Microphone instead.")

            #expect(delivered == ["Recording on MacBook Pro Microphone instead."], "вид \(style)")
            #expect(panel.model.notice == nil, "вид \(style)")
        }
    }

    @Test("в классическом виде уведомление остаётся подписью в панели и наружу не уходит")
    func classicKeepsTheNoticeInThePanel() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .classic

        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
        var delivered: [String] = []
        panel.externalNotice = { delivered.append($0) }
        panel.show()
        defer { panel.hide() }

        panel.showNotice("Recording on MacBook Pro Microphone instead.")

        #expect(panel.model.notice == "Recording on MacBook Pro Microphone instead.")
        #expect(delivered.isEmpty)
    }
}

extension RecordingPanelTests {
    @Test("Сводка не забирает клики и не скрывает следующую запись")
    func feedbackLifetime() async throws {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .classic
        let model = RecordingPanelModel(levelProvider: { 0 }, preferences: preferences)
        let panel = RecordingPanel(model: model)
        defer { panel.hide() }
        let display: any RecordingPanelPresenting = panel
        display.setDictationProfile(DictationProfileLabel(mode: nil))
        display.show(phase: .recording)
        display.showNotice("Запись с другого микрофона")
        #expect(panel.panel.frame.height > RecordingPanel.panelSize.height)
        display.showProcessing()
        #expect(panel.panel.frame.size == RecordingPanel.panelSize)
        display.finishDictation(pasted: true, rewrite: nil)
        #expect(model.feedback == .finished(pasted: true, rewrite: nil))
        #expect(panel.panel.ignoresMouseEvents)
        display.show(phase: .connecting)
        display.show(phase: .recording)
        try await Task.sleep(for: .milliseconds(1300))
        #expect(panel.panel.isVisible)
        #expect(!panel.panel.ignoresMouseEvents)
        #expect(model.feedback == .listening)
        display.showProcessing()
        display.finishDictation(pasted: true, rewrite: nil)
        display.showCall(phase: .recording, level: { 0 })
        #expect(model.dictationProfile == nil)
        #expect(!panel.panel.ignoresMouseEvents)
    }

    @Test("В компактном режиме итог не задерживает скрытие окна")
    func miniFinishesImmediately() {
        var (preferences, cleanUp) = makePreferences()
        defer { cleanUp() }
        preferences.recordingWindow = .mini
        let panel = RecordingPanel(model: RecordingPanelModel(levelProvider: { 0 }, preferences: preferences))
        panel.show(phase: .recording)
        panel.showProcessing()
        panel.finishDictation(pasted: true, rewrite: nil)
        #expect(!panel.panel.isVisible)
    }
}
