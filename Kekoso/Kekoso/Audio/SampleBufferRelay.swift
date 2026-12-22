//
//  SampleBufferRelay.swift
//  Kekoso
//

import AVFoundation
import CoreMedia
import Foundation
import os

/// Приёмник сэмплов `AVCaptureAudioDataOutputSampleBufferDelegate`, вынесенный из
/// `MicrophoneCapture` отдельным `@unchecked Sendable`-классом — по тому же принципу, что
/// `CaptureBufferState`/`NotificationObserverToken` в `AudioThreadState.swift`. AVFoundation
/// зовёт `captureOutput(_:didOutput:from:)` синхронно на `audioQueue`, а это не async-контекст:
/// достучаться из него до `MainActor`-изолированного владельца напрямую нельзя.
///
/// Pitfall 1 обязателен к соблюдению буквально: если очередь занята, когда пришли новые
/// сэмплы, SDK **молча** их отбрасывает («those samples will be automatically dropped when
/// they become sufficiently late») — без единой ошибки. Поэтому здесь только извлечение
/// сэмплов, даунмикс и запись в `CaptureBufferState`, никакой другой работы.
nonisolated final class SampleBufferRelay: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let state: CaptureBufferState
    private let logger: Logger

    /// Выставляются владельцем сразу после инициализации — до того, как делегат вообще может
    /// быть подключён к `AVCaptureAudioDataOutput` внутри `configureSessionIfNeeded()`, поэтому
    /// конкурентной записи и чтения этих свойств не бывает.
    var onAudioFlowing: (() -> Void)?
    var onMicrophoneLive: (() -> Void)?

    /// Зовётся не больше одного раза за сессию — когда устройство отдало буфер в формате,
    /// непригодном для записи. Отдельный канал нужен потому, что этот отказ не проходит через
    /// `throw` из `start()`: сессия к тому моменту уже поднялась штатно.
    var onUnusableFormat: ((AudioCaptureError) -> Void)?

    init(state: CaptureBufferState, logger: Logger) {
        self.state = state
        self.logger = logger
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // Pitfall 8: ASBD проверяется на КАЖДОМ буфере, а не только на первом — внешние
        // микрофоны меняют формат между записями (митигация FB16500782).
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return
        }
        let asbd = asbdPointer.pointee
        let channelCount = Int(asbd.mChannelsPerFrame)
        do {
            try CaptureSessionLogic.validate(sampleRate: asbd.mSampleRate, channelCount: channelCount)
        } catch {
            // Тихий отказ запрещён: устройство, систематически отдающее негодный формат, даёт
            // на экране проверки ровно ту же картинку, что молчащий человек, — плоскую волну.
            // Наружу сообщаем один раз за сессию (`observeUnusableFormat`), и логируем тоже
            // один раз: негодным приходит не один буфер, а все подряд, десятки раз в секунду.
            if state.observeUnusableFormat() {
                let failure = (error as? AudioCaptureError)
                    ?? .invalidInputFormat(sampleRate: asbd.mSampleRate, channelCount: channelCount)
                let rate = Int(asbd.mSampleRate)
                logger.error(
                    "unusable buffer format (\(rate, privacy: .public) Hz, \(channelCount, privacy: .public) ch)"
                )
                onUnusableFormat?(failure)
            }
            return
        }

        guard let interleaved = Self.extractInterleavedSamples(from: sampleBuffer) else { return }

        // Разбор на каналы и сведение — одним проходом, без промежуточных массивов на канал:
        // на горячем пути остаются ровно две аллокации (сам буфер выше и моно здесь), а учёт
        // буфера — один захват блокировки вместо трёх (`record`).
        let mono = CaptureSessionLogic.downmixInterleavedToMono(interleaved, channelCount: channelCount)
        let observation = state.record(mono)

        // Буфер уже остановленной сессии не имеет права ни попасть в запись, ни поднять
        // колбэки следующей (REV-26) — `record` его отбрасывает, а здесь просто нечего звать.
        guard observation.wasAccepted else { return }

        if observation.isFirstBuffer {
            onAudioFlowing?()
        }
        if observation.becameLive {
            onMicrophoneLive?()
        }
    }

    /// Разбирает `CMSampleBuffer` в плоский массив чередующихся Float32-сэмплов.
    ///
    /// Pitfall 6: `blockBuffer` держит память, на которую указывает `audioBufferList` — читать
    /// её можно, только пока он жив, поэтому чтение обёрнуто в `withExtendedLifetime`: без
    /// этого оптимизатор вправе освободить `blockBuffer` сразу после последнего присваивания
    /// ему, то есть до того, как мы прочли данные, — use-after-free.
    ///
    /// Pitfall 7: длина буфера не постоянна (165–171 сэмпл замерено на этой машине) — считается
    /// из фактического `mDataByteSize`, а не берётся константой.
    ///
    /// `static`, а не приватный метод экземпляра: разбор ничего не знает о состоянии реле, а
    /// тестам нужен вход в него без живого захвата — `CMSampleBuffer` с аудио собирается
    /// вручную (см. `SampleBufferRelayTests`). Это самый опасный код аудио-слоя, и оставлять
    /// его непроверяемым было нельзя.
    static func extractInterleavedSamples(from sampleBuffer: CMSampleBuffer) -> [Float]? {
        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        // Формат из `audioSettings()` — чередующийся (interleaved) PCM, то есть ровно один
        // буфер на весь кадр, а не один буфер на канал.
        guard status == noErr, audioBufferList.mNumberBuffers == 1 else { return nil }

        let samples: [Float] = withExtendedLifetime(blockBuffer) {
            let audioBuffer = audioBufferList.mBuffers
            guard let mData = audioBuffer.mData else { return [] }
            let sampleCount = Int(audioBuffer.mDataByteSize) / MemoryLayout<Float>.size
            guard sampleCount > 0 else { return [] }
            let floatPointer = mData.assumingMemoryBound(to: Float.self)
            return Array(UnsafeBufferPointer(start: floatPointer, count: sampleCount))
        }
        return samples.isEmpty ? nil : samples
    }
}
