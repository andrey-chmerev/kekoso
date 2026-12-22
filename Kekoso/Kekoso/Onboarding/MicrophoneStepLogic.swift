//
//  MicrophoneStepLogic.swift
//  Kekoso
//

import SwiftUI

// Правила экрана проверки микрофона, отделённые от самого экрана: `MicrophoneStepView` вырос
// за пятьсот строк, а всё в этом файле — чистые функции и один value-тип, которые тестируются
// без хостинга SwiftUI. Та же граница, что между `MicrophoneCapture` и `AudioThreadState`.

/// Что показывает экран проверки микрофона прямо сейчас.
enum MicrophoneProbeState: Equatable {
    /// Слушаем, сигнала пока не было — это нормальное начальное состояние.
    case listening

    /// Из тэпа не пришло ни одного буфера. Это не про громкость: аудио не течёт вообще,
    /// то есть проблема в движке или в разрешении, а не в устройстве.
    case noAudioFlow

    /// С железа пришёл ненулевой сэмпл: устройство работает.
    case live

    /// Устройство отдаёт поток цифровых нулей достаточно долго, чтобы это перестало быть
    /// похожим на молчание пользователя.
    case noSignal
}

/// Правила экрана проверки микрофона.
///
/// Ключевая ветка, которую легко не заметить: устройство, отдающее **механические нули**
/// (виртуальное устройство без источника, не поднявшийся Bluetooth-линк), выглядит на экране
/// ровно как молчащий пользователь — плоская волна. Разница в том, что во втором случае
/// человеку надо говорить громче, а в первом — выбрать другой вход в списке этого же экрана,
/// и путать эти два совета значит уводить диагностику не туда. Поэтому пустая волна дольше
/// `noSignalTimeout`
/// превращается в явную ошибку, а не остаётся пустой волной.
///
/// Плоская волна означает одно из **трёх**, и все три чинятся по-разному:
/// человек молчит (ждём), устройство отдаёт нули (сменить вход), буферов нет вовсе
/// (почти всегда разрешение микрофона). Сваливать их в один вердикт — значит давать
/// пользователю совет, который в двух случаях из трёх не поможет.
nonisolated enum MicrophoneStepLogic {
    /// Сколько ждать первого ненулевого сэмпла, прежде чем признать устройство немым.
    static let noSignalTimeout: TimeInterval = 3

    /// Состояние экрана по факту наличия сигнала и времени, прошедшему с начала прослушивания.
    static func probeState(
        hasLiveSignal: Bool,
        hasAudioFlow: Bool,
        elapsed: TimeInterval
    ) -> MicrophoneProbeState {
        if hasLiveSignal { return .live }
        guard elapsed >= noSignalTimeout else { return .listening }
        // Буферы не пришли вовсе — устройство тут ни при чём.
        return hasAudioFlow ? .noSignal : .noAudioFlow
    }

    /// Подпись под волной.
    static func statusText(for state: MicrophoneProbeState, deviceName: String?) -> String {
        switch state {
        case .listening:
            return Localized.text("Say something — the wave should move.")
        case .live:
            return Localized.text("Kekoso can hear you.")
        case .noSignal:
            // AC9: совет ведёт в список ниже, а не в системные настройки — выбор входа теперь
            // работает изнутри приложения, и отправлять человека наружу означает посылать его
            // туда, где для этой проблемы больше нечего делать.
            let device = deviceName.map { "“\($0)”" } ?? Localized.text("This device")
            return Localized.text("""
                \(device) isn’t sending any sound at all — not even silence. \
                Check that it’s connected and switched on, or choose another input below.
                """)
        case .noAudioFlow:
            return Localized.text("""
                No audio is reaching Kekoso at all — the recorder never started. \
                This is usually the microphone permission: check that Kekoso is switched on \
                under Privacy & Security → Microphone, then reopen this step.
                """)
        }
    }

    /// Имя устройства, с которого идёт запись. `nil` — устройств ввода в системе нет.
    static func displayName(for device: AudioInputDevice?) -> String {
        device?.name ?? Localized.text("No input device")
    }

    /// Решает, можно ли прямо сейчас (пере)стартовать пробу микрофона, или захват занят чужой
    /// сессией и надо подождать (REV-3, вход).
    ///
    /// Диктовка вытесняет пробу, проба не вытесняет диктовку. `MicrophoneCapture.start()` не
    /// проверяет занятость сам — безусловный вызов во время чужой записи стирает уже
    /// накопленные сэмплы (`state.reset()`) и переставляет `activeSessionID` на пробу, после
    /// чего `cancel(session:)` этого же экрана при выходе обрывает чужую диктовку. Разрешаем
    /// звать `start()`, только если захват свободен, либо занят НАШЕЙ ЖЕ предыдущей сессией
    /// (например, смена устройства в `Picker` этого экрана — обычный перезапуск, не чужая
    /// запись).
    static func shouldStartProbe(isCapturing: Bool, ownsCurrentSession: Bool) -> Bool {
        !isCapturing || ownsCurrentSession
    }

    /// Повторять ли попытку запуска на очередном тике часов экрана (REV-42).
    ///
    /// Одного `isWaitingForCapture` мало: тик приходит независимо от того, видит ли человек
    /// экран, а `releaseProbe()` доезжает через `onChange`. Повтор без проверки видимости
    /// означал бы, что экран в фоне сам себе возвращает микрофон — и снова глушит хоткей,
    /// ровно то, против чего написан REV-22.
    static func shouldRetryStart(isWaitingForCapture: Bool, isProbeActive: Bool) -> Bool {
        isWaitingForCapture && isProbeActive
    }

    /// Держит ли экран проверки захват прямо сейчас — по факту **видимости** окна, а не факту
    /// его существования (REV-22).
    ///
    /// Резерв (`AudioCapture.isReservedByProbe`) глушит диктовку по глобальному хоткею, и это
    /// допустимо ровно до тех пор, пока экран пробы у человека перед глазами: там видно, почему
    /// хоткей молчит. Ни сворачивание окна, ни уход в другое приложение `onDisappear` не
    /// вызывают — вьюха остаётся в иерархии, — поэтому привязка к её существованию оставляла
    /// хоткей мёртвым без единого признака.
    ///
    /// Сигналов нужно ровно два, и один другой не заменяет: `.inactive` — это неактивное
    /// **приложение** (Cmd+Tab, Cmd+H), а свёрнутое окно активного приложения остаётся
    /// `.active`, потому что само приложение никуда не уходило. Сворачивание видно только
    /// через `NSWindow.isMiniaturized` (`WindowMiniaturizationReporter`).
    static func shouldHoldProbe(for state: ControlActiveState, isMiniaturized: Bool) -> Bool {
        !isMiniaturized && state != .inactive
    }

    /// Подпись на время, пока окно в фоне и проба отпущена. Молчать здесь нельзя: отсчёт
    /// «сигнала не было» в этот момент не идёт, и без объяснения экран показал бы человеку
    /// вердикт «устройство молчит», полученный тогда, когда его никто не слушал.
    ///
    /// `var`, а не `let`: язык интерфейса меняется без перезапуска, и сохранённое однажды
    /// значение застряло бы на языке первого обращения. Тот же довод — у всех подписей ниже.
    static var probePausedText: String {
        Localized.text("""
            The check is paused while this window is in the background — \
            bring it back to the front and Kekoso will start listening again.
            """)
    }

    /// Подпись на время, пока не завершится предыдущий запуск захвата (`alreadyStarting`).
    /// Отличается от `captureBusyText` намеренно: записи в этот момент нет, и обещать её
    /// человеку — врать. Ожидание разрешается тиком часов экрана.
    static var startPendingText: String {
        Localized.text("Kekoso is still getting the microphone ready — one moment.")
    }

    /// Подпись на время ожидания, пока чужая запись (диктовка) не освободит захват.
    /// Не текст ошибки: ситуация нормальная и разрешится сама, `startListening()` повторяет
    /// попытку на каждом тике часов экрана.
    static var captureBusyText: String {
        Localized.text("Kekoso is recording right now — the check will resume in a moment.")
    }

    /// Текст ошибки запуска захвата. Отдельно от «сигнала нет»: не сумевший подняться движок
    /// и молчащее устройство выглядят на экране одинаково, а причины у них разные.
    static func startupErrorText(for error: Error) -> String {
        guard let captureError = error as? AudioCaptureError else {
            return Localized.text("Kekoso couldn’t start listening: \(error.localizedDescription)")
        }
        switch captureError {
        case .invalidInputFormat(let sampleRate, let channelCount):
            return Localized.text("""
                Your system input reports an unusable format (\(Int(sampleRate)) Hz, \
                \(channelCount) channels), so Kekoso can’t record from it. \
                Pick a different input in System Settings → Sound.
                """)
        case .alreadyStarting:
            // До экрана проверки микрофона эта ошибка не доходит: там она перехвачена отдельной
            // веткой и переводит экран в ожидание с повтором (`startPendingText`, REV-41).
            // Пустая строка — для остальных вызывающих: показывать человеку нечего, запуск идёт.
            return ""
        case .deviceSelectionFailed(let uid):
            let device = uid.map { "“\($0)”" } ?? Localized.text("The selected input")
            return Localized.text("""
                \(device) couldn’t be used for recording. \
                Pick a different input in System Settings → Sound.
                """)
        case .sessionFailedToStart(let reason):
            return Localized.text("""
                Kekoso couldn’t start listening: \(reason). \
                Check your microphone connection and try again.
                """)
        }
    }
}

/// Обмен колбэками захвата на время экрана микрофона (REV-3).
///
/// Вынесено из `MicrophoneStepView` отдельной структурой, чтобы восстановление прежних
/// владельцев проверялось юнит-тестом на `AudioCapture` напрямую — хостинг настоящего SwiftUI
/// `View` ради проверки `onAppear`/`onDisappear` в этом проекте не заведён (нет ViewInspector),
/// а свойство критично: живая диктовка, чей `onAudioFlowing` экран подменил на время своей
/// пробы, без восстановления осталась бы без перехода панели из «подключаюсь…» в запись.
struct CaptureCallbackHandoff {
    private var previousMicrophoneLive: (() -> Void)?
    private var previousAudioFlowing: (() -> Void)?
    private var previousDeviceChange: ((DeviceChangeOutcome) -> Void)?
    private var previousUnusableInputFormat: ((AudioCaptureError) -> Void)?

    /// Идёт ли обмен прямо сейчас. Нужен ради повторного `begin`: экран зовёт его на каждом
    /// запуске прослушивания (смена устройства в `Picker`, повтор после ожидания), и без этой
    /// проверки второй вызов запомнил бы «прежними владельцами» собственные замыкания экрана —
    /// после чего `end` вернул бы на место их, а не настоящих владельцев.
    private var isActive = false

    /// Запоминает текущих владельцев колбэков и ставит вместо них свои.
    mutating func begin(
        on capture: AudioCapture,
        onMicrophoneLive: @escaping () -> Void,
        onAudioFlowing: @escaping () -> Void,
        onDeviceChange: @escaping (DeviceChangeOutcome) -> Void,
        onUnusableInputFormat: @escaping (AudioCaptureError) -> Void
    ) {
        if !isActive {
            previousMicrophoneLive = capture.onMicrophoneLive
            previousAudioFlowing = capture.onAudioFlowing
            previousDeviceChange = capture.onDeviceChange
            previousUnusableInputFormat = capture.onUnusableInputFormat
            isActive = true
        }
        capture.onMicrophoneLive = onMicrophoneLive
        capture.onAudioFlowing = onAudioFlowing
        capture.onDeviceChange = onDeviceChange
        capture.onUnusableInputFormat = onUnusableInputFormat
    }

    /// Возвращает запомненных владельцев на место. Повторный вызов без `begin` ничего не
    /// делает — иначе выход с экрана, ничего не занимавшего, обнулил бы чужие колбэки.
    mutating func end(on capture: AudioCapture) {
        guard isActive else { return }
        capture.onMicrophoneLive = previousMicrophoneLive
        capture.onAudioFlowing = previousAudioFlowing
        capture.onDeviceChange = previousDeviceChange
        capture.onUnusableInputFormat = previousUnusableInputFormat
        previousMicrophoneLive = nil
        previousAudioFlowing = nil
        previousDeviceChange = nil
        previousUnusableInputFormat = nil
        isActive = false
    }
}
