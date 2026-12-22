//
//  AudioDeviceWatcher.swift
//  Kekoso
//

import CoreAudio
import Foundation

/// Чистые решения наблюдателя за устройствами: какие уведомления HAL заслуживают реакции и
/// когда несколько подряд идущих уведомлений схлопнуть в одно обновление списка.
///
/// Живое железо (реальный `AudioObjectAddPropertyListenerBlock`) в юнит-тесте не воспроизвести,
/// поэтому вся логика, которую можно проверить без HAL, вынесена сюда отдельно от самого
/// `AudioDeviceWatcher`.
nonisolated enum AudioDeviceWatcherLogic {
    /// Окно дебаунса: серия уведомлений, пришедших одна за другой (например, при отключении
    /// устройства HAL шлёт несколько подряд), схлопывается в одно обновление списка вместо
    /// того, чтобы перечитывать HAL на каждое. Механизм — общий `DebounceWindow`, тот же, что
    /// у `InputSelectionLogic`; длина окна своя: железу на переключение нужно больше времени,
    /// чем человеку на второй клик.
    static let window = DebounceWindow(interval: 0.4)

    static var debounceInterval: TimeInterval { window.interval }

    /// Три селектора, на которые подписан наблюдатель. Список устройств, смена системного
    /// умолчания, перезапуск `coreaudiod` — остальные уведомления HAL (громкость, sample rate
    /// и т. п.) наблюдателя не касаются. Единый источник правды и для фильтра адресов, и для
    /// самой подписки/отписки в `AudioDeviceWatcher`.
    static let watchedSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultInputDevice,
        kAudioHardwarePropertyServiceRestarted
    ]

    /// Стоит ли реагировать на пачку адресов, пришедшую в листенер разом.
    ///
    /// По документации Apple массив адресов «may contain addresses for properties for which
    /// the listener is not signed up» — HAL может подмешать чужие адреса. Проверять нужно
    /// каждый элемент, а не полагаться на то, что пришло ровно то, на что подписывались.
    static func shouldReact(to addresses: [AudioObjectPropertyAddress]) -> Bool {
        let selectors = Set(watchedSelectors)
        return addresses.contains { selectors.contains($0.mSelector) }
    }

    /// Нужна ли переподписка листенеров.
    ///
    /// После `kAudioHardwarePropertyServiceRestarted` (перезапуск `coreaudiod`) Apple прямо
    /// требует переустановить заново любое состояние клиента, включая добавленные листенеры —
    /// иначе наблюдатель навсегда перестаёт получать уведомления.
    static func needsResubscription(addresses: [AudioObjectPropertyAddress]) -> Bool {
        addresses.contains { $0.mSelector == kAudioHardwarePropertyServiceRestarted }
    }

    /// Нужно ли схлопнуть текущее событие с уже запланированным обновлением, а не заводить
    /// для него отдельное. См. `DebounceWindow.shouldCoalesce`.
    static func shouldCoalesce(elapsedSincePrevious elapsed: TimeInterval) -> Bool {
        window.shouldCoalesce(elapsedSincePrevious: elapsed)
    }
}

/// Живой список устройств ввода: подписывается на HAL и переотдаёт актуальный
/// `AudioDeviceRegistry.inputDevices()` при каждом относящемся к устройствам изменении.
///
/// Класс живёт вне изоляции актора: колбэк HAL приходит на выделенной `DispatchQueue`, а не на
/// `MainActor`, и смешивать его состояние с изолированным актором означало бы читать это
/// состояние с чужого потока. Мутируемое состояние защищено блокировкой — по тому же образцу,
/// что и `NotificationObserverToken` в `AudioThreadState.swift`.
nonisolated final class AudioDeviceWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private let queue: DispatchQueue

    private var continuation: AsyncStream<[AudioInputDevice]>.Continuation?
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var pendingWorkItem: DispatchWorkItem?
    private var pendingResubscribe = false
    private var lastEventTime: DispatchTime?

    /// Поток списков устройств ввода. Первое значение — снимок текущего состояния в момент
    /// создания наблюдателя, дальше — только изменения (список изменился, сменилось умолчание,
    /// перезапустился `coreaudiod`).
    let updates: AsyncStream<[AudioInputDevice]>

    init(queue: DispatchQueue = DispatchQueue(label: "app.kekoso.audio-device-watcher")) {
        self.queue = queue

        var capturedContinuation: AsyncStream<[AudioInputDevice]>.Continuation?
        updates = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation

        subscribeListeners()
        emitSnapshot()
    }

    deinit {
        lock.lock()
        let workItem = pendingWorkItem
        pendingWorkItem = nil
        lock.unlock()
        workItem?.cancel()

        unsubscribeListeners()
        continuation?.finish()
    }

    // MARK: - Подписка на HAL

    /// Три листенера — по одному на селектор, все на одном и том же экземпляре блока и одной
    /// и той же очереди. Отписка требует ровно того же блока и той же очереди, поэтому блок
    /// хранится в свойстве, а не создаётся заново на каждый вызов.
    private func subscribeListeners() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] count, addressesPointer in
            let addresses = Array(UnsafeBufferPointer(start: addressesPointer, count: Int(count)))
            self?.handleListenerCallback(addresses: addresses)
        }
        lock.lock()
        listenerBlock = block
        lock.unlock()

        for selector in AudioDeviceWatcherLogic.watchedSelectors {
            var address = Self.address(for: selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }
    }

    private func unsubscribeListeners() {
        lock.lock()
        let block = listenerBlock
        listenerBlock = nil
        lock.unlock()
        guard let block else { return }

        for selector in AudioDeviceWatcherLogic.watchedSelectors {
            var address = Self.address(for: selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }
    }

    private static func address(for selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    // MARK: - Обработка уведомлений

    /// Тело листенера: только фильтрация адресов и async-перепост на свою очередь — HAL отсюда
    /// не трогаем. Синхронный вызов `AudioObjectRemovePropertyListenerBlock` прямо из стека
    /// вызова HAL — известный источник дедлока, поэтому даже переподписка на 'srst' случается
    /// позже, уже на отложенном срабатывании дебаунса.
    private func handleListenerCallback(addresses: [AudioObjectPropertyAddress]) {
        guard AudioDeviceWatcherLogic.shouldReact(to: addresses) else { return }
        let resubscribeRequested = AudioDeviceWatcherLogic.needsResubscription(addresses: addresses)

        queue.async { [weak self] in
            self?.scheduleDebouncedUpdate(resubscribeRequested: resubscribeRequested)
        }
    }

    /// Планирует обновление списка через окно дебаунса. Если внутри окна уже есть запланированное
    /// срабатывание, отдельное новое не заводится — оно и так подхватит актуальный список на
    /// момент огня, а серия событий тем самым схлопывается в одно обновление.
    private func scheduleDebouncedUpdate(resubscribeRequested: Bool) {
        let now = DispatchTime.now()

        lock.lock()
        if resubscribeRequested { pendingResubscribe = true }
        let elapsed = DebounceWindow.secondsElapsed(from: lastEventTime, to: now)
        lastEventTime = now
        let hasPendingFire = pendingWorkItem != nil
        lock.unlock()

        if hasPendingFire, AudioDeviceWatcherLogic.shouldCoalesce(elapsedSincePrevious: elapsed) {
            return
        }

        let workItem = DispatchWorkItem { [weak self] in self?.fireUpdate() }
        lock.lock()
        pendingWorkItem = workItem
        lock.unlock()
        queue.asyncAfter(deadline: .now() + AudioDeviceWatcherLogic.debounceInterval, execute: workItem)
    }

    private func fireUpdate() {
        lock.lock()
        let shouldResubscribe = pendingResubscribe
        pendingResubscribe = false
        pendingWorkItem = nil
        lock.unlock()

        if shouldResubscribe {
            unsubscribeListeners()
            subscribeListeners()
        }
        emitSnapshot()
    }

    private func emitSnapshot() {
        continuation?.yield(AudioDeviceRegistry.inputDevices())
    }
}
