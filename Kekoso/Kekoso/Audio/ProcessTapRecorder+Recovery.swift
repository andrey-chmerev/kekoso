//
//  ProcessTapRecorder+Recovery.swift
//  Kekoso
//

import AudioToolbox
import CoreAudio
import Foundation
import os

/// Переживание смены железа посреди записи.
///
/// Тап живёт на конкретном устройстве вывода. Человек надевает наушники — и старый агрегат
/// продолжает исправно работать, слушая то, чего человек больше не слышит (research.md
/// `call-recording`, Pitfall 7). Снаружи это выглядит как «вторая половина созвона не
/// записалась», причём без единой ошибки.
///
/// Поэтому смена вывода отслеживается и агрегат пересобирается на лету — **в те же файлы**:
/// новый файл на середине разговора означал бы две записи вместо одной и разъехавшиеся
/// таймкоды в стенограмме.
nonisolated extension ProcessTapRecorder {
    /// Начинает следить за устройством вывода по умолчанию.
    ///
    /// Слушатель ставится на системный объект — тот же приём, что в `AudioDeviceWatcher` для
    /// устройств ввода.
    func startWatchingOutputDevice(for recording: ActiveRecording) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let listener: AudioObjectPropertyListenerBlock = { [weak self, weak recording] _, _ in
            guard let recording else { return }
            self?.handleOutputDeviceChange(for: recording)
        }
        recording.outputListener = listener

        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            lifecycleQueue,
            listener
        )
    }

    /// Снимает слежение — обязательно до сноса записи, иначе колбэк придёт на уже освобождённое
    /// состояние.
    func stopWatchingOutputDevice(for recording: ActiveRecording) {
        guard let listener = recording.outputListener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            lifecycleQueue,
            listener
        )
        recording.outputListener = nil
    }

    /// Устройство вывода сменилось: решить и сделать.
    private func handleOutputDeviceChange(for recording: ActiveRecording) {
        guard owns(recording), recording.rebuildAttempts == 0,
              let currentUID = try? CoreAudioProperties.defaultOutputDeviceUID() else { return }
        guard ProcessTapLogic.shouldRebuildAggregate(
            currentOutputUID: currentUID,
            aggregateOutputUID: recording.outputUID
        ) else { return }

        rebuildAggregate(for: recording, newOutputUID: currentUID)
    }

    /// Пересобирает агрегат на новом выводе, не трогая файлы дорожек.
    ///
    /// Тап остаётся прежним: он снимает системный звук, а не звук конкретного устройства, — а вот
    /// агрегат привязан к главному подустройству и обязан переехать.
    private func rebuildAggregate(for recording: ActiveRecording, newOutputUID: String) {
        recording.rebuildAttempts += 1
        ioQueue.sync { recording.enabledIO = nil }

        do {
            guard recording.resources.releaseAggregate() else {
                throw SystemAudioCaptureError.audioCleanupPending
            }
            try rebuildAggregateDevice(for: recording, outputUID: newOutputUID)

            // Новый агрегат может работать на другой частоте, чем прежний: она берётся не у
            // тапа, а у собранного устройства, и смена наушников на динамики её меняет. Файлы
            // остаются прежними — им сообщается новая частота потока, и дальше сэмплы приводятся
            // к частоте файла. Иначе вторая половина созвона легла бы в файл ускоренной.
            // Сигнал пробуждения переезжает вместе с агрегатом: движок остаётся на прежнем
            // устройстве вывода и новое будить перестаёт, а без этого тап на нём замолчит.
            keepAlive.restart()

            let rate = ProcessTapLogic.recordingSampleRate(
                aggregateRate: CoreAudioProperties.nominalSampleRate(of: recording.resources.aggregateID),
                tapRate: recording.session.sampleRate
            )
            recording.writers.values.forEach { $0.setSourceSampleRate(rate) }

            try startIO(for: recording)
            recording.outputUID = newOutputUID
            recording.rebuildAttempts = RecordingRecoveryLogic.attemptsAfterSuccessfulRebuild()
        } catch {
            keepAlive.stop()
            logger.error("Пересборка аудиовыхода: \(String(describing: error), privacy: .public)")
            switch RecordingRecoveryLogic.rebuildFailed(attemptsSoFar: recording.rebuildAttempts) {
            case .finish(let reason):
                finishAfterFailedRecovery(recording, reason: reason)
            case .rebuildAggregate:
                // Без ввода-вывода уведомления о новом устройстве может больше не быть.
                lifecycleQueue.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self, weak recording] in
                    guard let self, let recording, self.owns(recording) else { return }
                    let outputUID = (try? CoreAudioProperties.defaultOutputDeviceUID()) ?? newOutputUID
                    self.rebuildAggregate(for: recording, newOutputUID: outputUID)
                }
            case .continueRecording:
                break
            }
        }
    }

    /// Дорожка исчезла: писать её больше нечем.
    ///
    /// Запись при этом продолжается тем, что осталось (R15): микрофон в чехле не повод потерять
    /// час разговора с собеседниками.
    func handleTrackLost(_ track: RecordingTrack, for recording: ActiveRecording) {
        let before = Set(recording.writers.keys)
        let writer = ioQueue.sync { recording.writers.removeValue(forKey: track) }
        writer?.close()

        switch RecordingRecoveryLogic.trackLost(track, remaining: before) {
        case .continueRecording:
            onTrackLost?(track)
        case .finish(let reason):
            finishAfterFailedRecovery(recording, reason: reason)
        case .rebuildAggregate:
            break
        }
    }
}
