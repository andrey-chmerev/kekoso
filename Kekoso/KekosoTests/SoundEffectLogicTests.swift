//
//  SoundEffectLogicTests.swift
//  KekosoTests
//

import AppKit
import Foundation
import Testing
@testable import Kekoso

@Suite("Звуки границ записи (SoundEffectLogic)")
struct SoundEffectLogicTests {
    @Test("выключенный набор молчит на обоих моментах")
    func offPlaysNothing() {
        #expect(SoundEffectLogic.resourceName(for: .off, cue: .start) == nil)
        #expect(SoundEffectLogic.resourceName(for: .off, cue: .stop) == nil)
        #expect(SoundEffectLogic.soundURL(for: .off, cue: .start) == nil)
    }

    @Test("у Classic старт и остановка — разные варианты щелчка")
    func classicStartAndStopDiffer() {
        let start = SoundEffectLogic.resourceName(for: .classic, cue: .start)
        let stop = SoundEffectLogic.resourceName(for: .classic, cue: .stop)

        #expect(start != nil && stop != nil)
        #expect(start != stop)
    }

    @Test("у Simple обе границы звучат одним звуком — набор задуман как одна отметка")
    func simpleUsesOneSound() {
        let start = SoundEffectLogic.resourceName(for: .simple, cue: .start)
        let stop = SoundEffectLogic.resourceName(for: .simple, cue: .stop)

        #expect(start != nil)
        #expect(start == stop)
    }

    @Test("наборы не пересекаются: Simple и Classic не звучат одним и тем же файлом")
    func stylesDoNotShareSounds() {
        let simple = [SoundEffectCue.start, .stop].compactMap {
            SoundEffectLogic.resourceName(for: .simple, cue: $0)
        }
        let classic = [SoundEffectCue.start, .stop].compactMap {
            SoundEffectLogic.resourceName(for: .classic, cue: $0)
        }

        #expect(Set(simple).isDisjoint(with: Set(classic)))
    }

    @Test("каждый файл звука лежит в сборке — иначе набор молча не звучал бы")
    func everySoundFileIsBundled() {
        for style in SoundEffectStyle.allCases where style != .off {
            for cue in [SoundEffectCue.start, .stop] {
                let url = SoundEffectLogic.soundURL(for: style, cue: cue, bundle: .main)
                #expect(url != nil, "в бандле нет звука \(style.rawValue)/\(cue)")
                if let url {
                    #expect(FileManager.default.fileExists(atPath: url.path))
                }
            }
        }
    }

    @Test("громкость вне диапазона приводится к границам")
    func volumeIsClamped() {
        #expect(SoundEffectLogic.clampedVolume(-3) == 0)
        #expect(SoundEffectLogic.clampedVolume(42) == 1)
        #expect(SoundEffectLogic.clampedVolume(0.5) == 0.5)
    }

    @Test("у каждого набора своя непустая подпись")
    func titlesAreDistinct() {
        let titles = SoundEffectStyle.allCases.map(\.title)

        #expect(titles == ["Simple", "Classic", "Off"])
        #expect(Set(titles).count == titles.count)
    }

    // MARK: - Настройки

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "SoundEffectLogicTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:)")
            return (.standard, suiteName)
        }
        return (defaults, suiteName)
    }

    @Test("по умолчанию звук включён набором Simple: без панели он единственный признак записи")
    func defaultStyleIsSimple() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AppPreferences(defaults: defaults).soundEffects == .simple)
    }

    @Test("выбранный набор переживает перезапуск, мусор деградирует в Simple")
    func styleSurvivesRestartAndGarbageDegrades() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var preferences = AppPreferences(defaults: defaults)

        preferences.soundEffects = .classic
        #expect(AppPreferences(defaults: defaults).soundEffects == .classic)

        defaults.set("fanfare", forKey: "soundEffects")
        #expect(AppPreferences(defaults: defaults).soundEffects == .simple)
    }

    @Test("громкость по умолчанию — 0.7, а честно выбранная тишина не подменяется умолчанием")
    func volumeDefaultAndExplicitZero() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var preferences = AppPreferences(defaults: defaults)

        #expect(preferences.soundEffectVolume == 0.7)

        // Ноль, выбранный человеком, — это выбор, а не «ключа нет»: подменять его умолчанием
        // значило бы возвращать звук тому, кто убрал громкость до нуля.
        preferences.soundEffectVolume = 0
        #expect(AppPreferences(defaults: defaults).soundEffectVolume == 0)
    }

    @Test("громкость вне диапазона приводится к границам и при записи, и при чтении")
    func volumeIsClampedInPreferences() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var preferences = AppPreferences(defaults: defaults)

        preferences.soundEffectVolume = 5
        #expect(AppPreferences(defaults: defaults).soundEffectVolume == 1)

        defaults.set(-2.0, forKey: "soundEffectVolume")
        #expect(AppPreferences(defaults: defaults).soundEffectVolume == 0)
    }
}
