//
//  ProcessTapRecorder+Device.swift
//  Kekoso
//

import AudioToolbox
import CoreAudio
import Foundation
import os

/// Разговор с Core Audio: тап на устройстве вывода и агрегат, в котором он живёт рядом с
/// микрофоном.
///
/// Отдельным файлом от самого рекордера: там жизненный цикл записи — проверить, что второй нет,
/// поднять файлы, начать слежение за устройством, — а здесь единственная тема, подъём железа.
nonisolated extension ProcessTapRecorder {
    /// Поднимает железо под запись: тап, агрегат и раскладку каналов.
    ///
    /// Отдельно от `start`, потому что это самостоятельный сюжет: там жизненный цикл записи —
    /// проверить, что второй нет, поднять файлы, начать слежение, — а здесь разговор с Core
    /// Audio. Здесь же снимается замер этапов (`PhaseTimer`, тот же, что у очереди
    /// распознавания): «запись начинается долго» — ощущение, по которому нельзя выбрать, что
    /// чинить, а полем 2026-08-29 между нажатием и первым сэмплом прошло 12,3 секунды.
    ///
    /// Зовётся с `lifecycleQueue`.
    func raiseDevice(
        id: UUID,
        trackURL: @escaping (RecordingTrack) -> URL,
        resources: inout ProcessTapResources
    ) throws -> ActiveRecording {
        let tapTimer = PhaseTimer()
        let outputUID = try CoreAudioProperties.defaultOutputDeviceUID()
        try makeTap(id: &resources.tapID)
        let format = try Self.tapFormat(of: resources.tapID)
        try ProcessTapLogic.validate(
            sampleRate: format.mSampleRate,
            channelCount: Int(format.mChannelsPerFrame)
        )
        let tapElapsed = tapTimer.elapsed

        let aggregateTimer = PhaseTimer()
        let microphoneUID = microphoneDeviceUID ?? CoreAudioProperties.defaultInputDeviceUID()
        let microphoneChannels = microphoneUID
            .map { CoreAudioProperties.channelCount(ofDeviceWithUID: $0) } ?? 0
        try makeAggregate(
            tapID: resources.tapID,
            outputUID: outputUID,
            microphoneUID: microphoneChannels > 0 ? microphoneUID : nil,
            deviceID: &resources.aggregateID
        )

        // Раскладка и частота — по **собранному** агрегату, а не по формату тапа: тап описывает
        // устройство вывода, а сэмплы идут из агрегата, и частоты у них расходятся
        // (`CoreAudioProperties.nominalSampleRate`).
        let session = CallRecordingSession(
            id: id,
            startedAt: Date(),
            layout: ProcessTapLogic.layout(
                systemChannelCount: Int(format.mChannelsPerFrame),
                microphoneChannelCount: microphoneChannels
            ),
            sampleRate: ProcessTapLogic.recordingSampleRate(
                aggregateRate: CoreAudioProperties.nominalSampleRate(of: resources.aggregateID),
                tapRate: format.mSampleRate
            )
        )

        let recording = ActiveRecording(
            session: session,
            trackURL: trackURL,
            resources: resources,
            outputUID: outputUID
        )
        recording.startupPhases = [
            .init("tap", tapElapsed),
            .init("aggregate", aggregateTimer.elapsed)
        ]
        return recording
    }

    // MARK: - Тап

    /// Создаёт тап на весь системный звук — **без** исключения собственного процесса.
    ///
    /// Исключение здесь стояло ради AC5: чтобы в запись созвона не попали сигналы начала и конца
    /// диктовки. Полем 2026-08-30 выяснилось, что оно стоит всей записи.
    ///
    /// Тап не отдаёт **ни одного** буфера, пока на устройстве вывода нет звука, а микрофон сидит
    /// в том же агрегате и молчит вместе с ним. Замерено на живом железе: агрегат без тапа даёт
    /// первый буфер за 0,05 с, с тапом в тишине — не даёт вовсе за двадцать секунд, а со звуком
    /// на второй секунде — ровно на 2,40 с. Снаружи это выглядело как «запись начинается через
    /// минуту», и начало разговора пропадало.
    ///
    /// Разбудить тап собственным неслышимым сигналом (`OutputKeepAlive`) при включённом
    /// исключении **нельзя по построению**: он же нас и исключает — проверено, задержка
    /// оставалась. Без исключения та же связка даёт первый сэмпл за 0,06 с.
    ///
    /// Обещание AC5 теперь держит `CallAwareSoundEffectPlayer`: пока идёт запись созвона,
    /// приложение не издаёт звуков вовсе. Сам сигнал пробуждения в записи есть, но он −80 дБ —
    /// на сорок децибел тише самой тихой речи и неразличим ни ухом, ни моделью.
    ///
    /// `muteBehavior = .unmuted` — критично: тап умеет глушить оригинальный вывод, и включённый
    /// по недосмотру mute означал бы, что человек перестаёт слышать собеседника ровно в момент
    /// начала записи (research.md Pitfall 10).
    func makeTap(id tapID: inout AudioObjectID) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "Kekoso Call Recording"
        description.muteBehavior = CATapMuteBehavior.unmuted
        // Приватный тап не виден другим приложениям и не смущает человека лишним устройством в
        // Audio MIDI Setup (research.md Pitfall 13).
        description.isPrivate = true

        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr, tapID != CoreAudioProperties.unknownObject else {
            logger.error("Не удалось создать тап системного звука: OSStatus \(status)")
            throw SystemAudioCaptureError.tapCreationFailed(status: status)
        }
    }

    /// Формат, который тап сообщает о себе. Своей частоты у тапа нет — он отдаёт то, на чём
    /// работает устройство вывода, поэтому читать это нужно после создания, а не предполагать.
    static func tapFormat(of tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else {
            throw SystemAudioCaptureError.invalidTapFormat(sampleRate: 0, channelCount: 0)
        }
        return format
    }

    // MARK: - Агрегатное устройство

    /// Чьими часами живёт агрегат.
    ///
    /// **Микрофоном, когда он есть.** Полем 2026-08-30 замер показал, чего стоит обратное: тап,
    /// агрегат и старт ввода-вывода поднимаются за 0,1 с все вместе, а первый сэмпл приходит
    /// через 64,6 секунды — `AudioDeviceStart` уже вернулся, а колбэк не зовут. Часы агрегата
    /// шли от устройства вывода, а Bluetooth-гарнитура при простое гасит поток вывода: нет
    /// потока — нет тактов — не зовут никого, и микрофон в том же агрегате молчит заодно. Запись
    /// оживала ровно тогда, когда в системе что-нибудь начинало играть.
    ///
    /// Микрофон на время записи открыт всегда, поэтому такты от него идут с первой же секунды.
    /// Тап при этом не страдает: у него включена компенсация дрейфа, и подстроиться под чужие
    /// часы — ровно её работа.
    ///
    /// Вывод остаётся ответом на случай записи без микрофона: тогда часам взяться больше неоткуда.
    private func mainDeviceUID(outputUID: String, microphoneUID: String?) -> String {
        microphoneUID ?? outputUID
    }

    /// Собирает приватный агрегат из тапа и микрофона.
    ///
    /// Главное устройство агрегата — реальный вывод: тап снимает копию именно с него, и без
    /// главного подустройства агрегат не знает, чьими часами жить. Микрофон входит рядом
    /// подустройством с включённой компенсацией дрейфа — иначе к концу часового созвона дорожки
    /// разъедутся, и метки времени в стенограмме перестанут совпадать со звуком.
    func makeAggregate(
        tapID: AudioObjectID,
        outputUID: String,
        microphoneUID: String?,
        deviceID: inout AudioObjectID
    ) throws {
        let tapUUID = CoreAudioProperties.tapUID(of: tapID) ?? UUID().uuidString
        var subDevices: [[String: Any]] = []
        if let microphoneUID {
            subDevices.append([
                kAudioSubDeviceUIDKey: microphoneUID,
                kAudioSubDeviceDriftCompensationKey: 1
            ])
        }

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Kekoso Call Recording",
            kAudioAggregateDeviceUIDKey: "app.kekoso.Kekoso.call-recording.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: mainDeviceUID(outputUID: outputUID, microphoneUID: microphoneUID),
            // Приватный агрегат не появляется у человека в списке звуковых устройств и исчезает
            // вместе с процессом — даже если приложение снесут посреди записи.
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapAutoStartKey: 1,
            kAudioAggregateDeviceSubDeviceListKey: subDevices,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUUID,
                kAudioSubTapDriftCompensationKey: 1
            ]]
        ]

        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &deviceID)
        guard status == noErr, deviceID != CoreAudioProperties.unknownObject else {
            logger.error("Не удалось создать агрегатное устройство: OSStatus \(status)")
            throw SystemAudioCaptureError.aggregateCreationFailed(status: status)
        }
    }
}
