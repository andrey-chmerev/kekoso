import AppKit
import SwiftUI
import Testing
@testable import Kekoso

@Suite("Пушистик — экран и движение")
struct CallRecordingMascotLogicTests {
    private func screen(originX: CGFloat = 0, top: CGFloat = 0) -> CallRecordingMascotLogic.Screen {
        CallRecordingMascotLogic.Screen(
            frame: CGRect(x: originX, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: originX, y: 36, width: 1512, height: 914),
            safeAreaTop: top,
            notchCenterX: top > 0 ? originX + 756 : nil
        )
    }

    @Test("Чёлка встроенного экрана имеет приоритет перед внешним монитором")
    func notchWins() {
        let screens = [screen(originX: -1512), screen(top: 32)]
        #expect(CallRecordingMascotLogic.screenIndex(in: screens, pointer: CGPoint(x: -500, y: 400)) == 1)
        let frame = CallRecordingMascotLogic.panelFrame(on: screens[1])
        #expect(frame.midX == 756)
        #expect(frame.maxY == 982)
        #expect(screens[1].frame.contains(frame))
    }

    @Test("Без чёлки выбирается монитор под указателем, включая отрицательные координаты")
    func externalDisplay() {
        let screens = [screen(), screen(originX: -1512)]
        #expect(CallRecordingMascotLogic.screenIndex(in: screens, pointer: CGPoint(x: -500, y: 400)) == 1)
        #expect(CallRecordingMascotLogic.panelFrame(on: screens[1]).midX == -756)
        #expect(CallRecordingMascotLogic.screenIndex(in: [], pointer: .zero) == nil)
    }

    @Test("При скрытой строке меню капсула остаётся в высоту камеры")
    func hiddenMenuBar() {
        let screen = CallRecordingMascotLogic.Screen(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            safeAreaTop: 32, notchCenterX: 740
        )
        let layout = CallRecordingMascotLogic.layout(on: screen)
        #expect(layout.frame.maxY == 982)
        #expect(layout.frame.midX == 740)
        #expect(layout.contentFrame.minY == 0)
        #expect(layout.frame.height == 32)
        #expect(layout.frame.minY == 950)
    }

    @Test("Узкий экран не обрезает окно индикатора")
    func narrowScreen() {
        let screen = CallRecordingMascotLogic.Screen(
            frame: CGRect(x: -200, y: 0, width: 200, height: 150),
            visibleFrame: CGRect(x: -200, y: 0, width: 200, height: 118),
            safeAreaTop: 32, notchCenterX: -190
        )
        #expect(screen.frame.contains(CallRecordingMascotLogic.panelFrame(on: screen)))
    }

    @Test("Компактная капсула не становится выше камеры")
    func wideNotch() {
        var display = screen(top: 37)
        display.notchWidth = 280
        let layout = CallRecordingMascotLogic.layout(on: display)
        #expect(layout.notchSize == CGSize(width: 280, height: 37))
        #expect(layout.frame.width == 388)
        #expect(layout.frame.height == 37)
        #expect(layout.frame.maxY == display.frame.maxY)
        #expect(layout.contentFrame.height == 37)
    }

    @Test("Без камеры капсула находится в строке меню")
    func islandOnUnnotchedDisplay() {
        let display = screen(originX: -1512)
        let layout = CallRecordingMascotLogic.layout(on: display)
        #expect(layout.frame.maxY == display.frame.maxY - 2)
        #expect(layout.notchSize.height == 0)
        #expect(display.frame.contains(layout.frame))
        #expect(layout.contentFrame.height == 28)
    }

    @Test("Маска камеры не затрагивает боковые участки капсулы")
    func cameraMasksTheCrossing() {
        let layout = CallRecordingMascotLogic.layout(on: screen(top: 32))
        let tracks = CallRecordingMascotLogic.visibleTracks(in: layout)
        #expect(tracks.count == 2)
        let center = CGPoint(x: layout.frame.width / 2, y: layout.frame.height / 2)
        #expect(!tracks.contains { $0.contains(center) })
        #expect(tracks.allSatisfy { $0.height == 32 && $0.minY == 0 })
    }

    @Test("Пушистик гуляет только слева, целиком оставаясь в маленьком боковом участке")
    func walkAndReturn() {
        let layout = CallRecordingMascotLogic.layout(on: screen(top: 32))
        let left = CallRecordingMascotLogic.compactPose(elapsed: 0, reduceMotion: false, layout: layout)
        let right = CallRecordingMascotLogic.compactPose(elapsed: 2.8, reduceMotion: false, layout: layout)
        #expect(right.horizontal > left.horizontal)
        #expect(!left.facesLeft)
        #expect(CallRecordingMascotLogic.compactPose(elapsed: 4, reduceMotion: false, layout: layout).facesLeft)
        for tick in 0..<500 {
            let pose = CallRecordingMascotLogic.compactPose(
                elapsed: Double(tick) / 10, reduceMotion: false, layout: layout
            )
            let center = layout.frame.width / 2 + pose.horizontal
            #expect(center >= 15)
            #expect(center <= 39)
            #expect(center + 15 < CallRecordingMascotLogic.visibleTracks(in: layout)[0].maxX)
            #expect(abs(pose.step) <= 1)
        }
    }

    @Test("Уменьшение движения останавливает проход, покачивание и лапки")
    func reduceMotion() {
        let layout = CallRecordingMascotLogic.layout(on: screen(top: 32))
        let still = CallRecordingMascotLogic.compactPose(elapsed: 0, reduceMotion: true, layout: layout)
        #expect(still.horizontal < 0)
        #expect(still.bounce == 0)
        #expect(still.step == 0)
        #expect(still.tilt == 0)
        #expect(still == CallRecordingMascotLogic.compactPose(elapsed: 42, reduceMotion: true, layout: layout))
    }

    @Test("Индикатор справа плавно тускнеет и снова загорается, не пропадая полностью")
    func recordingLightPulses() {
        let bright = CallRecordingMascotLogic.recordingOpacity(elapsed: 0, reduceMotion: false)
        let dim = CallRecordingMascotLogic.recordingOpacity(elapsed: 1.2, reduceMotion: false)
        let brightAgain = CallRecordingMascotLogic.recordingOpacity(elapsed: 2.4, reduceMotion: false)
        #expect(bright > 0.84 && bright < 0.86)
        #expect(dim > 0.49 && dim < 0.51)
        #expect(brightAgain > 0.84 && brightAgain < 0.86)
        #expect(CallRecordingMascotLogic.recordingOpacity(elapsed: 1.2, reduceMotion: true) == 1)
    }

    @Test("Справа есть зазор перед системными иконками, лампочка находится внутри чёрной части")
    func statusHasBreathingRoom() {
        let layout = CallRecordingMascotLogic.layout(on: screen(top: 38))
        #expect(layout.frame.width - layout.surfaceWidth == 16)
        let cameraRight = layout.frame.width / 2 + layout.notchSize.width / 2
        #expect(layout.statusCenterX - 4 > cameraRight)
        #expect(layout.statusCenterX + 4 < layout.surfaceWidth)
    }

    @Test("Каждый персонаж остаётся слева и разворачивается в своём ритме",
          arguments: RecordingMascotCharacter.allCases)
    func everyCharacterStaysInItsLane(character: RecordingMascotCharacter) {
        let layout = CallRecordingMascotLogic.layout(on: screen(top: 38))
        let start = CallRecordingMascotLogic.compactPose(
            elapsed: 0, reduceMotion: false, layout: layout, character: character
        )
        let turn = CallRecordingMascotLogic.compactPose(
            elapsed: character.halfWalkDuration, reduceMotion: false, layout: layout, character: character
        )
        #expect(turn.horizontal > start.horizontal)
        for tick in 0..<200 {
            let pose = CallRecordingMascotLogic.compactPose(
                elapsed: Double(tick) / 10, reduceMotion: false, layout: layout, character: character
            )
            let center = layout.frame.width / 2 + pose.horizontal
            #expect(center - 15 >= 0)
            #expect(center + 15 <= 54)
        }
        let still = CallRecordingMascotLogic.compactPose(
            elapsed: 0, reduceMotion: true, layout: layout, character: character
        )
        #expect(still.step == 0 && still.bounce == 0 && still.tilt == 0)
        #expect(still == CallRecordingMascotLogic.compactPose(
            elapsed: 47, reduceMotion: true, layout: layout, character: character
        ))
    }

    @Test("Осьминог повторяет фазу одобренного обратного прохода в обоих направлениях")
    func octopusUsesTheSameGaitInBothDirections() {
        let layout = CallRecordingMascotLogic.layout(on: screen(top: 38))
        let character = RecordingMascotCharacter.octopus
        for offset in [0.1, 0.25, 0.7, 1.3, 2.1, 3.0] {
            let forward = CallRecordingMascotLogic.compactPose(
                elapsed: offset, reduceMotion: false, layout: layout, character: character
            )
            let backward = CallRecordingMascotLogic.compactPose(
                elapsed: character.halfWalkDuration + offset,
                reduceMotion: false, layout: layout, character: character
            )
            #expect(!forward.facesLeft && backward.facesLeft)
            #expect(character.mirrorsSprite(movingLeft: forward.facesLeft))
            #expect(character.mirrorsSprite(movingLeft: backward.facesLeft))
            #expect(abs(forward.step - backward.step) < 0.00001)
            #expect(abs(forward.bounce - backward.bounce) < 0.00001)
            #expect(abs(forward.tilt - backward.tilt) < 0.00001)
            for tentacle in 0..<8 {
                let wave = CallRecordingMascotLogic.octopusWave(elapsed: offset, tentacle: tentacle)
                let reverseWave = CallRecordingMascotLogic.octopusWave(
                    elapsed: character.halfWalkDuration + offset, tentacle: tentacle
                )
                // Старый обратный проход начинался с 3,6 с при периоде щупалец 1,4 с.
                let approvedWave = CGFloat(sin((3.6 + offset) * .pi * 2 / 1.4 + Double(tentacle) * 0.9))
                #expect(abs(wave - reverseWave) < 0.00001)
                #expect(abs(wave - approvedWave) < 0.00001)
            }
        }
    }
}

@MainActor
@Suite("Пушистик — окно и настройки", .serialized)
struct CallRecordingMascotTests {
    @Test("Отрисованные кадры осьминога совпадают при смене направления движения")
    func octopusRenderingDoesNotFlip() throws {
        func raster(movingLeft: Bool) throws -> Data {
            let pose = CallRecordingMascotLogic.Pose(
                horizontal: 0, bounce: -0.2, tilt: 1.1, step: 0.7, facesLeft: movingLeft
            )
            let view = RecordingMascotCharacterView(character: .octopus, size: 60, elapsed: 0.7, pose: pose)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == 120 && image.height == 120)
            let bitmap = NSBitmapImageRep(cgImage: image)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        let forward = try raster(movingLeft: false)
        let backward = try raster(movingLeft: true)
        #expect(!forward.isEmpty)
        #expect(forward == backward)
        #expect(!RecordingMascotCharacter.fluffy.mirrorsSprite(movingLeft: false))
        #expect(RecordingMascotCharacter.fluffy.mirrorsSprite(movingLeft: true))
        #expect(!RecordingMascotCharacter.gecko.mirrorsSprite(movingLeft: false))
        #expect(RecordingMascotCharacter.gecko.mirrorsSprite(movingLeft: true))
    }

    @Test("Окно пропускает клики, не берёт фокус, живёт на всех рабочих столах")
    func unobtrusivePanel() {
        let panel = CallRecordingMascot.makePanel()
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.ignoresMouseEvents)
        #expect(!panel.hidesOnDeactivate)
        #expect(!panel.isReleasedWhenClosed)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.collectionBehavior.contains(.canJoinAllApplications))
    }

    @Test("Настройка включена по умолчанию и сохраняет явное выключение")
    func persistedPreference() throws {
        let name = "mascot-preference-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var preferences = AppPreferences(defaults: defaults)
        #expect(preferences.callRecordingMascotEnabled)
        preferences.callRecordingMascotEnabled = false
        #expect(!AppPreferences(defaults: defaults).callRecordingMascotEnabled)
    }

    @Test("Без выбора и при неизвестном значении персонажем остаётся пушистик")
    func fluffyIsTheDefault() throws {
        let name = "mascot-default-character-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppPreferences(defaults: defaults).callRecordingMascotCharacter == .fluffy)
        defaults.set("future-character", forKey: "callRecordingMascotCharacter")
        #expect(AppPreferences(defaults: defaults).callRecordingMascotCharacter == .fluffy)
    }

    @Test("Выбранный персонаж сохраняется и меняется в живой панели без нового окна",
          arguments: RecordingMascotCharacter.allCases)
    func characterSelectionIsApplied(character: RecordingMascotCharacter) throws {
        let name = "mascot-character-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var preferences = AppPreferences(defaults: defaults)
        preferences.callRecordingMascotCharacter = character
        #expect(AppPreferences(defaults: defaults).callRecordingMascotCharacter == character)
        let mascot = CallRecordingMascot(preferences: preferences, animatesEnding: false)
        defer { mascot.hide() }
        mascot.preview()
        #expect(mascot.model.character == character)
        let window = mascot.panel
        let frame = window.frame
        mascot.show()
        #expect(mascot.model.character == character)
        preferences.callRecordingMascotCharacter = character == .gecko ? .octopus : .gecko
        mascot.refresh()
        #expect(mascot.model.character == preferences.callRecordingMascotCharacter)
        #expect(mascot.panel === window)
        #expect(window.frame == frame)
    }

    @Test("Выключение во время записи сразу убирает окно и отключает отрисовку")
    func disablingDismissesContent() async throws {
        let name = "mascot-visibility-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var preferences = AppPreferences(defaults: defaults)
        let mascot = CallRecordingMascot(preferences: preferences, animatesEnding: false)
        defer { mascot.hide() }
        mascot.show()
        #expect(mascot.panel.contentView != nil)
        preferences.callRecordingMascotEnabled = false
        mascot.refresh()
        #expect(!mascot.panel.isVisible)
        #expect(mascot.panel.contentView == nil)
        preferences.callRecordingMascotEnabled = true
        mascot.refresh()
        #expect(mascot.panel.contentView != nil)
        mascot.hide()
        for _ in 0..<100 where mascot.panel.contentView != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(mascot.panel.contentView == nil)
        #expect(!mascot.panel.isVisible)
    }

    @Test("Старый таймер предпросмотра не скрывает начавшуюся запись")
    func previewCannotHideRecording() async throws {
        let name = "mascot-preview-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mascot = CallRecordingMascot(preferences: AppPreferences(defaults: defaults), animatesEnding: false)
        defer { mascot.hide() }
        mascot.preview(duration: .milliseconds(10))
        mascot.show()
        mascot.preview(duration: .milliseconds(10))
        try await Task.sleep(for: .milliseconds(30))
        #expect(mascot.panel.contentView != nil)
        #expect(mascot.panel.isVisible)
    }

    @Test("Показ не выдвигает панель: фактическое окно остаётся в строке меню после отрисовки")
    func actualWindowRemainsCompact() async throws {
        let name = "mascot-placement-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mascot = CallRecordingMascot(preferences: AppPreferences(defaults: defaults), animatesEnding: false)
        defer { mascot.hide() }
        mascot.show()
        let window = mascot.panel
        let expected = mascot.model.layout.frame
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.frame == expected)
        #expect(window.contentView?.bounds.size == expected.size)
        #expect(window.frame.height == mascot.model.layout.frame.height)
        mascot.hide()
        #expect(!window.isVisible)
        #expect(window.contentView == nil)
        mascot.show()
        #expect(mascot.panel === window)
        #expect(window.frame == expected)
    }

    @Test("Смена предпросмотра на запись убирает пометку предпросмотра")
    func previewChangesToRecording() throws {
        let name = "mascot-mode-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mascot = CallRecordingMascot(preferences: AppPreferences(defaults: defaults), animatesEnding: false)
        defer { mascot.hide() }
        mascot.preview()
        #expect(mascot.model.isPreview)
        mascot.show()
        #expect(!mascot.model.isPreview)
    }

    @Test("Остановка запускает короткое завершение, затем освобождает окно без изменения высоты")
    func finishingIsNotAbrupt() async throws {
        let name = "mascot-finish-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mascot = CallRecordingMascot(preferences: AppPreferences(defaults: defaults))
        mascot.show()
        let height = mascot.panel.frame.height
        mascot.hide()
        #expect(mascot.model.isFinishing)
        #expect(mascot.panel.isVisible)
        #expect(mascot.panel.contentView != nil)
        #expect(mascot.panel.frame.height == height)
        for _ in 0..<100 where mascot.panel.contentView != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!mascot.panel.isVisible)
        #expect(mascot.panel.contentView == nil)
    }

    @Test("Повторный старт отменяет старое завершение и не даёт ему спрятать новую запись")
    func restartingCancelsFinishing() async throws {
        let name = "mascot-restart-finish-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var preferences = AppPreferences(defaults: defaults)
        let mascot = CallRecordingMascot(preferences: preferences)
        defer {
            preferences.callRecordingMascotEnabled = false
            mascot.refresh()
        }
        mascot.show()
        let content = try #require(mascot.panel.contentView)
        mascot.hide()
        #expect(mascot.model.isFinishing)
        mascot.show()
        #expect(!mascot.model.isFinishing)
        try await Task.sleep(for: .milliseconds(450))
        #expect(mascot.panel.isVisible)
        #expect(mascot.panel.contentView === content)
    }

    @Test("Спрайт каждого персонажа входит в приложение и имеет прозрачный фон",
          arguments: RecordingMascotCharacter.allCases)
    func bundledSprite(character: RecordingMascotCharacter) throws {
        let image = try #require(NSImage(named: character.assetName))
        let data = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        #expect(bitmap.hasAlpha)
        #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
    }
}
