//
//  MicrophoneStepViewModelTests.swift
//  KekosoTests
//

import Foundation
import SwiftUI
import Testing
@testable import Kekoso

/// Тесты правил экрана проверки микрофона. Главное здесь — что поток цифровых нулей
/// отличается от молчащего пользователя: на экране они выглядят одинаково, а советы человеку
/// нужны противоположные. Живой микрофон и выключенные AirPods — ручная проверка
/// (plan.md, задача 25).
@Suite("Экран микрофона (MicrophoneStepLogic)")
struct MicrophoneStepViewModelTests {
    private var devices: [AudioInputDevice] {
        [
            AudioInputDevice(id: 51, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isDefault: true),
            AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false)
        ]
    }

    // MARK: - Детектор немого устройства

    @Test("в первые секунды тишина — это ещё не диагноз")
    func silenceIsNotYetAVerdict() {
        #expect(MicrophoneStepLogic.probeState(hasLiveSignal: false, hasAudioFlow: true, elapsed: 0) == .listening)
        #expect(MicrophoneStepLogic.probeState(hasLiveSignal: false, hasAudioFlow: true, elapsed: 2.9) == .listening)
    }

    @Test("долгий поток нулей превращается в явную ошибку, а не в пустую волну")
    func prolongedDigitalZerosBecomeAnError() {
        let state = MicrophoneStepLogic.probeState(
            hasLiveSignal: false,
            hasAudioFlow: true,
            elapsed: MicrophoneStepLogic.noSignalTimeout
        )

        #expect(state == .noSignal)
    }

    @Test("первый же ненулевой сэмпл снимает подозрение в любой момент")
    func liveSignalWinsOverTheTimeout() {
        #expect(MicrophoneStepLogic.probeState(hasLiveSignal: true, hasAudioFlow: true, elapsed: 0) == .live)
        #expect(MicrophoneStepLogic.probeState(hasLiveSignal: true, hasAudioFlow: true, elapsed: 60) == .live)
    }

    @Test("текст про немое устройство советует сменить вход в списке ниже, а не говорить громче (AC9)")
    func noSignalTextPointsAtTheDevice() {
        let text = MicrophoneStepLogic.statusText(for: .noSignal, deviceName: "AirPods Pro")

        #expect(text.contains("AirPods Pro"))
        #expect(text.contains("another input"))
        #expect(!text.contains("louder"))
        #expect(!text.contains("System Settings"), "выбор входа теперь работает изнутри приложения")
    }

    @Test("текст про немое устройство работает и без имени устройства")
    func noSignalTextSurvivesMissingDeviceName() {
        let text = MicrophoneStepLogic.statusText(for: .noSignal, deviceName: nil)

        #expect(!text.isEmpty)
        #expect(text.contains("This device"))
    }

    @Test("в состоянии прослушивания человека просят говорить")
    func listeningTextAsksToSpeak() {
        #expect(MicrophoneStepLogic.statusText(for: .listening, deviceName: nil).contains("Say something"))
    }

    // MARK: - Показ устройства

    @Test("устройство подписано именем, с которым человек его знает")
    func deviceIsNamed() {
        #expect(MicrophoneStepLogic.displayName(for: devices[0]) == "MacBook Pro Microphone")
    }

    @Test("отсутствие устройств ввода называется словами, а не пустотой")
    func missingDeviceIsNamed() {
        #expect(MicrophoneStepLogic.displayName(for: nil) == "No input device")
    }

    @Test("отсутствие буферов вовсе — это не молчащее устройство, а неработающая запись")
    func noBuffersIsADifferentDiagnosis() {
        let state = MicrophoneStepLogic.probeState(
            hasLiveSignal: false,
            hasAudioFlow: false,
            elapsed: MicrophoneStepLogic.noSignalTimeout
        )

        #expect(state == .noAudioFlow)

        let text = MicrophoneStepLogic.statusText(for: state, deviceName: "Микрофон MacBook Pro")
        #expect(text.contains("permission"), "чинится разрешением, а не сменой устройства")
        #expect(!text.contains("not even silence"))
    }

    // MARK: - Ошибка запуска отличается от молчащего устройства

    @Test("непригодный формат входа объясняется форматом, а не молчанием")
    func invalidFormatIsReportedAsSuch() {
        let text = MicrophoneStepLogic.startupErrorText(
            for: AudioCaptureError.invalidInputFormat(sampleRate: 0, channelCount: 0)
        )

        #expect(text.contains("unusable format"))
        #expect(!text.contains("not even silence"), "это другой диагноз, чем немое устройство")
    }

    @Test("непригодный формат отправляет менять вход туда, где это работает")
    func invalidFormatPointsAtSystemSettings() {
        let text = MicrophoneStepLogic.startupErrorText(
            for: AudioCaptureError.invalidInputFormat(sampleRate: 0, channelCount: 0)
        )

        #expect(text.contains("System Settings"), "внутри приложения выбора входа нет")
    }

    @Test("незнакомая ошибка запуска не остаётся без текста")
    func unknownStartupErrorStillHasText() {
        struct Unexpected: Error {}

        #expect(!MicrophoneStepLogic.startupErrorText(for: Unexpected()).isEmpty)
    }

    // MARK: - Решение «стартовать пробу или подождать» (shouldStartProbe, REV-3, вход)
    //
    // Диктовка вытесняет пробу, проба не вытесняет диктовку: `MicrophoneCapture.start()` не
    // проверяет занятость сам, и безусловный вызов во время чужой записи стирал бы уже
    // накопленные сэмплы диктовки, а следующий `cancel(session:)` этого же экрана при выходе
    // обрывал бы её. Здесь — только чистая логика решения, без живого захвата и без таймингов.

    @Test("захват свободен — пробу стартуем")
    func shouldStartProbeWhenCaptureIsFree() {
        #expect(MicrophoneStepLogic.shouldStartProbe(isCapturing: false, ownsCurrentSession: false))
    }

    @Test("захват занят чужой сессией — ждём, не стартуем")
    func shouldNotStartProbeWhenCaptureIsBusyWithAnotherSession() {
        #expect(!MicrophoneStepLogic.shouldStartProbe(isCapturing: true, ownsCurrentSession: false))
    }

    @Test("захват занят нашей же предыдущей сессией — перезапуск допустим (смена устройства)")
    func shouldStartProbeWhenCaptureIsBusyWithOwnSession() {
        #expect(MicrophoneStepLogic.shouldStartProbe(isCapturing: true, ownsCurrentSession: true))
    }

    // MARK: - Обмен колбэками захвата (CaptureCallbackHandoff, REV-3)
    //
    // Экран микрофона обязан вернуть колбэки прежним владельцам на выходе — иначе живая
    // диктовка (единственный захват на приложение), чей `onAudioFlowing` экран подменил на
    // время своей пробы, осталась бы без перехода панели из «подключаюсь…» в запись. Хостинга
    // настоящего SwiftUI `View` для проверки `onDisappear` в проекте нет — поведение проверяется
    // на `AudioCapture` напрямую, через `MockAudioCapture` (используется и в тестах конвейера
    // диктовки, `DictationCoordinatorTestSupport.swift`).

    @Test("begin запоминает прежних владельцев колбэков и ставит вместо них свои")
    @MainActor
    func beginInstallsNewCallbacksWhileRemembering() {
        let capture = MockAudioCapture(log: CallLog())
        var previousMicCalled = false
        capture.onMicrophoneLive = { previousMicCalled = true }

        var handoff = CaptureCallbackHandoff()
        var newMicCalled = false
        handoff.begin(
            on: capture,
            onMicrophoneLive: { newMicCalled = true },
            onAudioFlowing: {},
            onDeviceChange: { _ in },
            onUnusableInputFormat: { _ in }
        )

        capture.onMicrophoneLive?()

        #expect(newMicCalled, "во время работы экрана обязан звать НОВЫЙ колбэк")
        #expect(!previousMicCalled, "старый колбэк не должен звонить, пока экран активен")
    }

    @Test("end возвращает все три колбэка прежним владельцам")
    @MainActor
    func endRestoresAllThreePreviousOwners() {
        let capture = MockAudioCapture(log: CallLog())
        var previousMicCalled = false
        var previousFlowCalled = false
        var previousDeviceChangeCalled = false
        capture.onMicrophoneLive = { previousMicCalled = true }
        capture.onAudioFlowing = { previousFlowCalled = true }
        capture.onDeviceChange = { _ in previousDeviceChangeCalled = true }

        var handoff = CaptureCallbackHandoff()
        handoff.begin(
            on: capture,
            onMicrophoneLive: {},
            onAudioFlowing: {},
            onDeviceChange: { _ in },
            onUnusableInputFormat: { _ in }
        )

        handoff.end(on: capture)
        capture.onMicrophoneLive?()
        capture.onAudioFlowing?()
        capture.onDeviceChange?(.resumed(deviceName: nil))

        #expect(previousMicCalled)
        #expect(previousFlowCalled)
        #expect(previousDeviceChangeCalled)
    }

    @Test("повторный begin не подменяет запомненных владельцев собственными колбэками экрана")
    @MainActor
    func repeatedBeginKeepsOriginalOwners() {
        let capture = MockAudioCapture(log: CallLog())
        var previousFlowCalled = false
        capture.onAudioFlowing = { previousFlowCalled = true }

        var handoff = CaptureCallbackHandoff()
        handoff.begin(
            on: capture,
            onMicrophoneLive: {},
            onAudioFlowing: {},
            onDeviceChange: { _ in },
            onUnusableInputFormat: { _ in }
        )
        // Второй запуск прослушивания на том же экране: смена устройства в `Picker` или повтор
        // после ожидания освободившегося захвата.
        handoff.begin(
            on: capture,
            onMicrophoneLive: {},
            onAudioFlowing: {},
            onDeviceChange: { _ in },
            onUnusableInputFormat: { _ in }
        )

        handoff.end(on: capture)
        capture.onAudioFlowing?()

        #expect(previousFlowCalled, "прежним владельцем остаётся диктовка, а не сам экран")
    }

    @Test("end на экране, который открылся первым (без предыдущих владельцев), просто обнуляет колбэки")
    @MainActor
    func endWithNoPreviousOwnersClearsCallbacks() {
        let capture = MockAudioCapture(log: CallLog())
        var handoff = CaptureCallbackHandoff()
        handoff.begin(
            on: capture,
            onMicrophoneLive: {},
            onAudioFlowing: {},
            onDeviceChange: { _ in },
            onUnusableInputFormat: { _ in }
        )

        handoff.end(on: capture)

        #expect(capture.onMicrophoneLive == nil)
        #expect(capture.onAudioFlowing == nil)
        #expect(capture.onDeviceChange == nil)
        #expect(capture.onUnusableInputFormat == nil)
    }

    // MARK: - Резерв захвата живёт по видимости окна (shouldHoldProbe, REV-22)
    //
    // Резерв глушит диктовку по глобальному хоткею молча — и это допустимо ровно до тех пор,
    // пока экран пробы у человека перед глазами. Ни сворачивание окна, ни уход в другое
    // приложение `onDisappear` не вызывают, поэтому привязка к существованию вьюхи оставляла
    // хоткей мёртвым без единого признака.
    //
    // Сигналов ровно два, и подменять один другим нельзя: `.inactive` описывает неактивное
    // ПРИЛОЖЕНИЕ, а свёрнутое окно активного приложения остаётся `.active` — на этом первая
    // версия фикса и разошлась с находкой.

    @Test("окно перед человеком — проба держит захват")
    func probeHoldsCaptureWhileWindowIsKey() {
        #expect(MicrophoneStepLogic.shouldHoldProbe(for: .key, isMiniaturized: false))
    }

    @Test("окно приложения активно, но не ключевое — проба всё ещё на экране и держит захват")
    func probeHoldsCaptureWhileWindowIsActive() {
        #expect(MicrophoneStepLogic.shouldHoldProbe(for: .active, isMiniaturized: false))
    }

    @Test("приложение ушло в фон — захват отпускаем, иначе хоткей мёртв")
    func probeReleasesCaptureWhenAppIsInactive() {
        #expect(
            !MicrophoneStepLogic.shouldHoldProbe(for: .inactive, isMiniaturized: false),
            "иначе Cmd+Tab с шага микрофона молча глушит диктовку по хоткею"
        )
    }

    @Test("окно свёрнуто при активном приложении — захват всё равно отпускаем")
    func probeReleasesCaptureWhenWindowIsMiniaturized() {
        #expect(
            !MicrophoneStepLogic.shouldHoldProbe(for: .active, isMiniaturized: true),
            "свёрнутое окно активного приложения остаётся .active — одним controlActiveState не поймать"
        )
        #expect(
            !MicrophoneStepLogic.shouldHoldProbe(for: .key, isMiniaturized: true),
            "ключевым свёрнутое окно быть не должно, но приоритет всё равно у факта сворачивания"
        )
    }

    @Test("пауза объясняется словами и говорит, как её снять")
    func pausedProbeExplainsItself() {
        let text = MicrophoneStepLogic.probePausedText

        #expect(text.contains("paused"), "плоская волна в фоне не должна читаться как вердикт")
        #expect(text.contains("front"), "человеку нужно знать, чем пауза снимается")
        #expect(!text.contains("not even silence"), "это не диагноз устройству")
    }

    @Test("повтор запуска идёт только пока экран перед человеком")
    func retryHappensOnlyWhileProbeIsVisible() {
        #expect(
            MicrophoneStepLogic.shouldRetryStart(isWaitingForCapture: true, isProbeActive: true),
            "ожидание освобождения захвата разрешается именно повтором на тике часов"
        )
        #expect(
            !MicrophoneStepLogic.shouldRetryStart(isWaitingForCapture: true, isProbeActive: false),
            "экран в фоне не должен сам себе возвращать микрофон — это снова глушит хоткей"
        )
        #expect(!MicrophoneStepLogic.shouldRetryStart(isWaitingForCapture: false, isProbeActive: true))
        #expect(!MicrophoneStepLogic.shouldRetryStart(isWaitingForCapture: false, isProbeActive: false))
    }

    @Test("ожидание запуска не выдаёт себя за идущую запись")
    func startPendingTextDoesNotClaimRecording() {
        let pending = MicrophoneStepLogic.startPendingText

        #expect(!pending.isEmpty, "молчание здесь означало бы экран, который не слушает и не говорит")
        #expect(
            !pending.lowercased().contains("recording"),
            "записи в этот момент нет — обещать её человеку значит врать"
        )
        #expect(
            pending != MicrophoneStepLogic.captureBusyText,
            "у двух причин ожидания разные подписи: чужая диктовка и собственный незавершённый запуск"
        )
    }

    @Test("end возвращает прежнего владельца и у колбэка про негодный формат")
    @MainActor
    func endRestoresUnusableFormatOwner() {
        let capture = MockAudioCapture(log: CallLog())
        var previousCalled = false
        capture.onUnusableInputFormat = { _ in previousCalled = true }

        var handoff = CaptureCallbackHandoff()
        handoff.begin(
            on: capture,
            onMicrophoneLive: {},
            onAudioFlowing: {},
            onDeviceChange: { _ in },
            onUnusableInputFormat: { _ in }
        )
        handoff.end(on: capture)
        capture.onUnusableInputFormat?(.invalidInputFormat(sampleRate: 0, channelCount: 0))

        #expect(previousCalled)
    }
}

/// Одноразовость сигнала о негодном формате (REV-25).
///
/// Живёт рядом с тестами экрана микрофона, а не с тестами захвата, потому что смысл у этого
/// счётчика ровно один: дать экрану проверки один-единственный повод показать текст про
/// непригодный формат. Негодным приходит не один буфер, а все подряд, десятки раз в секунду, и
/// делегат захвата работает в real-time контексте — там нельзя сорить работой (Pitfall 1).
@Suite("Сигнал о негодном формате (CaptureBufferState)")
struct UnusableFormatSignalTests {
    @Test("о негодном формате сообщаем ровно один раз за сессию, а не на каждом буфере")
    func unusableFormatIsReportedOnce() {
        let state = CaptureBufferState()

        #expect(state.observeUnusableFormat(), "первый негодный буфер обязан прорваться наружу")
        #expect(!state.observeUnusableFormat())
        #expect(!state.observeUnusableFormat())
    }

    @Test("новая сессия записи получает право сообщить заново")
    func unusableFormatIsReportableAgainAfterReset() {
        let state = CaptureBufferState()
        _ = state.observeUnusableFormat()

        state.reset()

        #expect(state.observeUnusableFormat(), "иначе второй визит на экран проверки промолчал бы")
    }

    @Test("забор сэмплов тоже открывает счётчик для следующей сессии")
    func unusableFormatIsReportableAgainAfterTakingSamples() {
        let state = CaptureBufferState()
        _ = state.observeUnusableFormat()

        _ = state.takeSamples()

        #expect(state.observeUnusableFormat())
    }
}
