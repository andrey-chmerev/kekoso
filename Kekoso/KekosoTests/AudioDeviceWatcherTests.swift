//
//  AudioDeviceWatcherTests.swift
//  KekosoTests
//

import CoreAudio
import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики наблюдателя (`AudioDeviceWatcherLogic`). Живой HAL — реальные
/// `AudioObjectAddPropertyListenerBlock` и подключение/отключение устройств — в юнит-тесте
/// не воспроизвести, поэтому сами листенеры здесь не проверяются, только фильтр адресов,
/// признак переподписки и окно дебаунса.
@Suite("Наблюдатель за устройствами (AudioDeviceWatcherLogic)")
struct AudioDeviceWatcherTests {
    private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    // MARK: - shouldReact

    @Test("реагирует на изменение списка устройств")
    func reactsToDeviceListChange() {
        #expect(AudioDeviceWatcherLogic.shouldReact(to: [address(kAudioHardwarePropertyDevices)]))
    }

    @Test("реагирует на смену системного устройства по умолчанию")
    func reactsToDefaultDeviceChange() {
        #expect(AudioDeviceWatcherLogic.shouldReact(to: [address(kAudioHardwarePropertyDefaultInputDevice)]))
    }

    @Test("реагирует на перезапуск coreaudiod")
    func reactsToServiceRestart() {
        #expect(AudioDeviceWatcherLogic.shouldReact(to: [address(kAudioHardwarePropertyServiceRestarted)]))
    }

    @Test("не реагирует на чужое свойство, не входящее в наши три селектора")
    func ignoresUnrelatedProperty() {
        let unrelated = address(kAudioDevicePropertyVolumeScalar)
        #expect(!AudioDeviceWatcherLogic.shouldReact(to: [unrelated]))
    }

    @Test("реагирует, даже если наш адрес пришёл вперемешку с чужими")
    func reactsWhenOurAddressIsMixedWithNoise() {
        // HAL может прислать в одном вызове адреса чужих свойств вместе с нашими — реагировать
        // нужно по наличию хотя бы одного своего, не полагаясь на то, что массив однородный.
        let addresses = [address(kAudioDevicePropertyVolumeScalar), address(kAudioHardwarePropertyDevices)]
        #expect(AudioDeviceWatcherLogic.shouldReact(to: addresses))
    }

    @Test("пустой список адресов не даёт реакции")
    func emptyAddressListDoesNotReact() {
        #expect(!AudioDeviceWatcherLogic.shouldReact(to: []))
    }

    // MARK: - needsResubscription

    @Test("перезапуск coreaudiod требует переподписки")
    func serviceRestartRequiresResubscription() {
        let addresses = [address(kAudioHardwarePropertyServiceRestarted)]
        #expect(AudioDeviceWatcherLogic.needsResubscription(addresses: addresses))
    }

    @Test("изменение списка устройств само по себе переподписки не требует")
    func deviceListChangeAloneDoesNotRequireResubscription() {
        #expect(!AudioDeviceWatcherLogic.needsResubscription(addresses: [address(kAudioHardwarePropertyDevices)]))
    }

    @Test("смена умолчания сама по себе переподписки не требует")
    func defaultDeviceChangeAloneDoesNotRequireResubscription() {
        let addresses = [address(kAudioHardwarePropertyDefaultInputDevice)]
        #expect(!AudioDeviceWatcherLogic.needsResubscription(addresses: addresses))
    }

    @Test("переподписка нужна, даже если 'srst' пришёл вместе с другими адресами")
    func resubscriptionNeededEvenWhenMixedWithOtherAddresses() {
        let addresses = [address(kAudioHardwarePropertyDevices), address(kAudioHardwarePropertyServiceRestarted)]
        #expect(AudioDeviceWatcherLogic.needsResubscription(addresses: addresses))
    }

    // MARK: - shouldCoalesce (окно дебаунса)

    @Test("окно дебаунса лежит в диапазоне 300–500 мс, как требует задача")
    func debounceIntervalIsWithinRequiredRange() {
        #expect(AudioDeviceWatcherLogic.debounceInterval >= 0.3)
        #expect(AudioDeviceWatcherLogic.debounceInterval <= 0.5)
    }

    @Test("событие сразу после предыдущего схлопывается")
    func immediateFollowUpCoalesces() {
        #expect(AudioDeviceWatcherLogic.shouldCoalesce(elapsedSincePrevious: 0))
    }

    @Test("событие внутри окна дебаунса схлопывается")
    func eventInsideWindowCoalesces() {
        let insideWindow = AudioDeviceWatcherLogic.debounceInterval - 0.05
        #expect(AudioDeviceWatcherLogic.shouldCoalesce(elapsedSincePrevious: insideWindow))
    }

    @Test("событие ровно на границе окна уже не схлопывается")
    func eventExactlyAtBoundaryDoesNotCoalesce() {
        #expect(!AudioDeviceWatcherLogic.shouldCoalesce(elapsedSincePrevious: AudioDeviceWatcherLogic.debounceInterval))
    }

    @Test("событие позже окна дебаунса не схлопывается — заводит собственное окно")
    func eventAfterWindowDoesNotCoalesce() {
        let afterWindow = AudioDeviceWatcherLogic.debounceInterval + 0.1
        #expect(!AudioDeviceWatcherLogic.shouldCoalesce(elapsedSincePrevious: afterWindow))
    }

    @Test("бесконечный интервал (первое событие серии) не схлопывается")
    func infiniteElapsedDoesNotCoalesce() {
        #expect(!AudioDeviceWatcherLogic.shouldCoalesce(elapsedSincePrevious: .infinity))
    }
}
