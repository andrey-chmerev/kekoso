import Foundation
import os

extension AppEnvironment {
    /// Проба хоткея на экране онбординга: результат уходит в экран, а не в чужое приложение.
    /// Перехватчик снимается сразу после первого результата — дальше конвейер работает
    /// обычным образом.
    func runShortcutTrial(_ completion: @escaping (Result<String, ShortcutTrialFailure>) -> Void) {
        Task { @MainActor [self] in
            await activateDictation()
            guard let coordinator else {
                completion(.failure(.engineNotReady))
                return
            }
            coordinator.trialSink = { [weak self] result in
                self?.coordinator?.trialSink = nil
                completion(result)
            }
        }
    }

    /// Применяет изменённые настройки хоткея без перезапуска приложения.
    ///
    /// Настройки перечитываются заново: `AppPreferences` — обёртка над `UserDefaults`, и
    /// экземпляр, созданный в `init`, отдаёт текущие значения, но полагаться на это неявно
    /// не стоит.
    func reconfigureHotkey() {
        let current = AppPreferences()
        hotkey.configure(bindings: current.shortcuts)
        try? capture.selectInputDevice(uid: current.inputDeviceUID)
    }

    /// Сколько секунд глушение живёт без явного `setShortcutRecording(false)`, прежде чем
    /// снимается само (REV-15).
    ///
    /// Порядок тот же, что у `EventTapHotkeyMonitor.maxFnPushToTalkDuration`/
    /// `maxMouseGripDuration` — страховок той же фичи для той же беды («источник, который
    /// обязан сообщить об окончании, может этого не сделать»): назначение одного сочетания,
    /// даже с раздумьем, — секунды, а не минуты, так что 120 секунд — щедрый запас на «человека
    /// отвлекли», а не рабочая длительность сценария. Держать его дольше нельзя: приложение без
    /// глобальных хоткеев — это приложение, переставшее работать, и вечно ждать чужого сигнала
    /// об окончании здесь так же недопустимо, как и в push-to-talk.
    static let shortcutRecordingSafetyInterval: TimeInterval = 120

    /// Глушит и возвращает глобальные сочетания на время записи нового сочетания в настройках.
    ///
    /// Без этого настройка сочетания начиналась бы диктовкой: человек нажимает правый ⌘, чтобы
    /// назначить его на другое действие, а глобальный тап понимает это как «начать запись» —
    /// и запись идёт поверх окна настроек.
    ///
    /// Глушение сделано пустым набором назначений, а не снятием тапа: `stop()`/`start()`
    /// пересоздают `CGEventTap`, и на каждое открытие рекордера приходилась бы переустановка
    /// перехватчика всей клавиатуры вместе с риском, что после переподписи бинарника он
    /// установится живым и молчащим (см. doc-комментарий `EventTapHotkeyMonitor`). Пустой набор
    /// оставляет тап на месте и просто перестаёт с чем-либо совпадать.
    ///
    /// **Страховка (REV-15).** Владелец глушения обязан сам отвечать за то, чтобы оно не
    /// осталось навсегда, а не полагаться на то, что вью снаружи не забудет позвать `false` —
    /// `ConfigurationView` рендерится условно (`switch selection` в `MainWindowView`), и уход со
    /// страницы настроек посреди записи сочетания может уничтожить секцию с её `.onChange` в той
    /// же транзакции, в которой сам `recordingSlot` сбрасывается: SwiftUI не гарантирует ещё один
    /// проход диффинга для состояния, чей владелец в этой же операции выбывает из дерева. Тот же
    /// довод, что уже принят в этой фиче для push-to-talk (`EventTapHotkeyMonitor+Watchdog`):
    /// каждый вызов заново взводит один таймер (`invalidate()` перед созданием нового —
    /// повторный `true` не плодит второй), `false` снимает его без последствий, а по истечении
    /// набор возвращается сам, и причина уходит в лог.
    func setShortcutRecording(_ isRecording: Bool) {
        shortcutRecordingSafetyTimer?.invalidate()
        shortcutRecordingSafetyTimer = nil
        hotkey.configure(bindings: isRecording ? ShortcutBindings(bindings: [:]) : AppPreferences().shortcuts)
        guard isRecording else { return }
        shortcutRecordingSafetyTimer = Timer.scheduledTimer(
            withTimeInterval: Self.shortcutRecordingSafetyInterval, repeats: false
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                let seconds = Int(Self.shortcutRecordingSafetyInterval)
                self.logger.warning("shortcut recording safety net fired after \(seconds)s, restoring global hotkeys")
                self.setShortcutRecording(false)
            }
        }
    }
}
