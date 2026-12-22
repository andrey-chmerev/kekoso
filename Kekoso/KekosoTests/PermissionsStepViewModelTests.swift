//
//  PermissionsStepViewModelTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты правил экрана разрешений. Живое состояние TCC подменить нельзя, поэтому проверяется
/// то, что от него зависит: какие строки разблокированы и когда открываются ворота дальше.
/// Сам проход по экрану на машине без разрешений — ручная проверка (plan.md, задача 24).
@Suite("Экран разрешений (PermissionsStepLogic)")
struct PermissionsStepViewModelTests {
    private func snapshot(
        microphone: PermissionStatus,
        accessibility: PermissionStatus = .denied,
        postEvent: PermissionStatus = .denied
    ) -> PermissionsSnapshot {
        PermissionsSnapshot(microphone: microphone, accessibility: accessibility, postEvent: postEvent)
    }

    // MARK: - Строка микрофона

    @Test("непрошенный микрофон предлагает кнопку, а не отказ")
    func undeterminedMicrophoneOffersAllow() {
        #expect(PermissionsStepLogic.microphoneRow(snapshot(microphone: .notDetermined)) == .notRequested)
    }

    @Test("выданный микрофон отмечается как разрешённый")
    func authorizedMicrophoneIsAllowed() {
        #expect(PermissionsStepLogic.microphoneRow(snapshot(microphone: .authorized)) == .allowed)
    }

    @Test("отказанный микрофон ведёт в System Settings, потому что промпт больше не покажут")
    func deniedMicrophoneOffersSettings() {
        let state = PermissionsStepLogic.microphoneRow(snapshot(microphone: .denied))

        #expect(state == .denied)
        #expect(PermissionsStepLogic.microphoneExplanation(for: state)?.contains("only asks once") == true)
    }

    // MARK: - Строка клавиатуры

    @Test("строка клавиатуры заблокирована, пока не выдан микрофон")
    func keyboardRowIsLockedUntilMicrophone() {
        let state = PermissionsStepLogic.keyboardRow(snapshot(microphone: .notDetermined))

        #expect(state == .locked)
        #expect(PermissionsStepLogic.keyboardExplanation(for: state, gap: nil) != nil)
    }

    // MARK: - Какое право отсутствует

    @Test("недостающее доверие Accessibility называется прямо")
    func missingAccessibilityIsNamed() {
        let gap = PermissionsStepLogic.keyboardGap(
            snapshot(microphone: .authorized, accessibility: .denied, postEvent: .denied)
        )

        #expect(gap == .accessibility)
    }

    @Test("выданное доверие при отсутствующем праве отправлять события даёт другой диагноз")
    func missingPostEventIsDistinguished() {
        let gap = PermissionsStepLogic.keyboardGap(
            snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .denied)
        )

        #expect(gap == .postEvent, "два разных права требуют двух разных подсказок")
    }

    @Test("оба права на месте — жаловаться не на что")
    func noGapWhenEverythingIsGranted() {
        let gap = PermissionsStepLogic.keyboardGap(
            snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .authorized)
        )

        #expect(gap == nil)
    }

    @Test("подсказка про право отправлять события сообщает, что тумблер его НЕ покрывает")
    func postEventHintSaysTheToggleIsNotEnough() {
        let text = PermissionsStepLogic.keyboardExplanation(for: .denied, gap: .postEvent)

        #expect(text?.contains("separate permission") == true, "ровно об это и споткнулся пользователь")
        // Раньше здесь советовали нажать «Allow». Поле 2026-09-02 показало, что в этом
        // состоянии нажимать нечего: право отдаётся только новому процессу, и честный совет —
        // перезапуск, а не кнопка, которая ничего не сделает.
        #expect(text?.contains("restart") == true, "и должно быть сказано, что на самом деле помогает")
    }

    @Test("подсказка про Accessibility предлагает и кнопку, и настройки")
    func accessibilityHintOffersBothRoutes() {
        let text = PermissionsStepLogic.keyboardExplanation(for: .denied, gap: .accessibility)

        #expect(text?.contains("Click Allow") == true)
        #expect(text?.contains("Accessibility") == true)
    }

    @Test("отказ в любом из двух прав не оставляет строку без объяснения")
    func deniedRowAlwaysExplainsItself() {
        for gap in [KeyboardPermissionGap.accessibility, .postEvent] {
            let text = PermissionsStepLogic.keyboardExplanation(for: .denied, gap: gap)
            #expect(text?.isEmpty == false)
        }
    }

    @Test("строка клавиатуры разрешена только когда выданы ОБА права — доверие и отправка событий")
    func keyboardRowNeedsBothAccessibilityAndPostEvent() {
        let both = snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .authorized)
        #expect(PermissionsStepLogic.keyboardRow(both) == .allowed)

        let onlyTrust = snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .denied)
        #expect(
            PermissionsStepLogic.keyboardRow(onlyTrust) == .denied,
            "иначе диктовка запишет звук, распознает его и молча не вставит"
        )
    }

    // MARK: - Ворота

    @Test("дальше не пускает, пока не выданы все три разрешения")
    func continueRequiresEveryPermission() {
        #expect(!PermissionsStepLogic.canContinue(.allDenied))
        #expect(!PermissionsStepLogic.canContinue(
            snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .denied)
        ))
        #expect(PermissionsStepLogic.canContinue(
            snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .authorized)
        ))
    }

    @Test("экран разрешений — шаг с воротами, микрофон — нет")
    func gatingMatchesTheStepsThatMatter() {
        #expect(OnboardingGating.gatesContinue(.permissions))
        #expect(OnboardingGating.gatesContinue(.model))
        #expect(OnboardingGating.gatesContinue(.shortcut))

        #expect(!OnboardingGating.gatesContinue(.microphone), "у устройства ввода есть рабочий дефолт")
        #expect(!OnboardingGating.gatesContinue(.welcome))
    }

    // MARK: - Объяснения

    @Test("выданное и непрошенное разрешение не требуют объяснений")
    func nothingToExplainWhenFine() {
        #expect(PermissionsStepLogic.microphoneExplanation(for: .allowed) == nil)
        #expect(PermissionsStepLogic.microphoneExplanation(for: .notRequested) == nil)
        #expect(PermissionsStepLogic.keyboardExplanation(for: .allowed, gap: nil) == nil)
    }

    @Test("объяснение про клавиатуру говорит, что именно сломается")
    func keyboardExplanationSaysWhatBreaks() {
        let text = PermissionsStepLogic.keyboardExplanation(for: .denied, gap: .accessibility)

        #expect(text?.contains("cannot type for you") == true)
    }

    @Test("выданное доверие Accessibility НЕ выдаёт право отправлять события")
    func accessibilityGrantDoesNotImplyPostEvent() {
        // Регрессия на реальный тупик: экран показывал только «Open Settings», человек
        // включал тумблер Универсального доступа, а строка оставалась красной, потому что
        // право отправлять события тумблером не выдаётся — только системным запросом.
        let afterTogglingAccessibility = snapshot(
            microphone: .authorized,
            accessibility: .authorized,
            postEvent: .denied
        )

        #expect(PermissionsStepLogic.keyboardRow(afterTogglingAccessibility) == .denied)
        #expect(PermissionsStepLogic.keyboardGap(afterTogglingAccessibility) == .postEvent)
        #expect(!PermissionsStepLogic.canContinue(afterTogglingAccessibility))
    }

    // MARK: - Экран, который переспрашивает сам

    /// Поле 2026-09-02: человек включил тумблер Универсального доступа, вернулся в онбординг —
    /// строка осталась красной. Помогло только то, что он сам догадался закрыть и открыть
    /// приложение; догадываться человек не должен.
    @Test("пока разрешения не выданы, экран продолжает спрашивать систему сам")
    func screenKeepsAskingUntilEverythingIsGranted() {
        let missing = snapshot(microphone: .authorized, accessibility: .denied, postEvent: .denied)

        #expect(PermissionsStepLogic.shouldKeepPolling(missing))
    }

    @Test("когда всё выдано, опрос прекращается")
    func pollingStopsOnceReady() {
        let ready = snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .authorized)

        #expect(!PermissionsStepLogic.shouldKeepPolling(ready), "таймер на готовом экране жёг бы батарею впустую")
    }

    @Test("перезапуск предлагается только тому, кто уже пробовал выдать доступ")
    func restartIsOfferedOnlyAfterAnAttempt() {
        let missing = snapshot(microphone: .authorized, accessibility: .denied, postEvent: .denied)

        #expect(!PermissionsStepLogic.shouldOfferRestart(missing, hasAttempted: false),
                "до первой попытки кнопка «перезапустить» читается как «приложение сломано»")
        #expect(PermissionsStepLogic.shouldOfferRestart(missing, hasAttempted: true))
    }

    @Test("на выданных разрешениях перезапуск не предлагается, сколько бы попыток ни было")
    func restartIsNotOfferedWhenEverythingWorks() {
        let ready = snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .authorized)

        #expect(!PermissionsStepLogic.shouldOfferRestart(ready, hasAttempted: true))
    }

    /// Поле 2026-09-02, второй шаг того же сценария: человек включил Универсальный доступ,
    /// экран честно подхватил его за секунду — и упёрся во второе право, которое тумблером не
    /// выдаётся вовсе. Читать инструкцию про «вторую, отдельную настройку» вместо действия он
    /// не должен: экран просит это право сам.
    @Test("когда не хватает только права отправлять события, экран запрашивает его сам")
    func postEventIsRequestedWithoutAskingTheUserToReadInstructions() {
        let onlyPostEventMissing = snapshot(
            microphone: .authorized,
            accessibility: .authorized,
            postEvent: .denied
        )

        #expect(PermissionsStepLogic.shouldAutoRequestPostEvent(onlyPostEventMissing, alreadyRequested: false))
    }

    @Test("запрос уходит ровно один раз, а не на каждом тике опроса")
    func postEventIsRequestedOnlyOnce() {
        let onlyPostEventMissing = snapshot(
            microphone: .authorized,
            accessibility: .authorized,
            postEvent: .denied
        )

        // Промпт раз в секунду — это не помощь, а осада.
        #expect(!PermissionsStepLogic.shouldAutoRequestPostEvent(onlyPostEventMissing, alreadyRequested: true))
    }

    @Test("пока нет доверия Accessibility, право отправлять события само не запрашивается")
    func postEventIsNotRequestedBeforeAccessibility() {
        // До доверия запрос бессмысленен (см. `keyboardGap`), и промпт выскочил бы раньше,
        // чем человек сделал первый шаг.
        let nothingGranted = snapshot(microphone: .authorized, accessibility: .denied, postEvent: .denied)

        #expect(!PermissionsStepLogic.shouldAutoRequestPostEvent(nothingGranted, alreadyRequested: false))
    }

    @Test("на полностью выданных разрешениях ничего не запрашивается")
    func nothingIsRequestedWhenEverythingIsGranted() {
        let ready = snapshot(microphone: .authorized, accessibility: .authorized, postEvent: .authorized)

        #expect(!PermissionsStepLogic.shouldAutoRequestPostEvent(ready, alreadyRequested: false))
    }

    @Test("пояснение к перезапуску называет причину, а не просто просит перезапустить")
    func restartExplanationNamesTheCause() {
        let missing = snapshot(microphone: .authorized, accessibility: .denied, postEvent: .denied)
        let text = PermissionsStepLogic.restartExplanation(missing)

        #expect(text.contains("System Settings"))
        #expect(text.contains("old answer"))
    }

    // MARK: - Право отправлять события: реактивно не лечится

    /// Поле 2026-09-02, разбор по системному логу: `CGRequestPostEventAccess()` не доходит до
    /// `tccd` вовсе — за весь прогон в логе нет ни одного обращения к `kTCCServicePostEvent`,
    /// только к `kTCCServiceAccessibility`. Ответ приходит из кеша, снятого процессом при
    /// старте, и меняет его лишь новый процесс. Значит кнопка «проверить» в этом состоянии
    /// обещает то, чего не может сделать.
    @Test("когда не хватает только права отправлять события, «проверить» не показывается")
    func recheckIsHiddenWhenOnlyPostEventIsMissing() {
        let onlyPostEventMissing = snapshot(
            microphone: .authorized,
            accessibility: .authorized,
            postEvent: .denied
        )

        #expect(!PermissionsStepLogic.shouldOfferRecheck(onlyPostEventMissing))
    }

    @Test("для доверия Accessibility «проверить» остаётся — там перепроверка работает")
    func recheckStaysWhereItWorks() {
        let accessibilityMissing = snapshot(
            microphone: .authorized,
            accessibility: .denied,
            postEvent: .denied
        )

        #expect(PermissionsStepLogic.shouldOfferRecheck(accessibilityMissing))
    }

    @Test("перезапуск предлагается сразу, без предварительных бесполезных попыток")
    func restartIsOfferedImmediatelyForPostEvent() {
        let onlyPostEventMissing = snapshot(
            microphone: .authorized,
            accessibility: .authorized,
            postEvent: .denied
        )

        #expect(PermissionsStepLogic.shouldOfferRestart(onlyPostEventMissing, hasAttempted: false))
        #expect(PermissionsStepLogic.isRestartPrimary(onlyPostEventMissing),
                "там, где перезапуск — единственное работающее действие, он и выглядит главным")
    }

    @Test("в остальных состояниях перезапуск остаётся запасным действием")
    func restartStaysSecondaryElsewhere() {
        let accessibilityMissing = snapshot(
            microphone: .authorized,
            accessibility: .denied,
            postEvent: .denied
        )

        #expect(!PermissionsStepLogic.isRestartPrimary(accessibilityMissing))
    }

    @Test("объяснение перезапуска для этого права говорит именно про новый процесс")
    func postEventRestartExplanationIsSpecific() {
        let onlyPostEventMissing = snapshot(
            microphone: .authorized,
            accessibility: .authorized,
            postEvent: .denied
        )

        #expect(PermissionsStepLogic.restartExplanation(onlyPostEventMissing).contains("freshly started"))
    }

    @Test("строка клавиатуры больше не советует нажимать кнопку, которая не поможет")
    func keyboardExplanationStopsPromisingTheButton() {
        let text = PermissionsStepLogic.keyboardExplanation(for: .denied, gap: .postEvent)

        #expect(text?.contains("restart") == true)
        #expect(text?.contains("Click Allow") != true, "нажимать «Разрешить» в этом состоянии бесполезно")
    }
}
