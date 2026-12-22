//
//  CaptureSessionLogic.swift
//  Kekoso
//

import AVFoundation
import Foundation

/// Чистая логика сессии захвата звука на `AVCaptureSession` — настройки аудиовыхода,
/// разбор чередующегося буфера на каналы и валидация формата, вынесенные из бэкенда, чтобы
/// тестироваться без реального `AVCaptureSession` и живого устройства (по образцу
/// `AudioCaptureLogic` рядом). Живой бэкенд — `MicrophoneCapture`, а на буферах эти правила
/// применяет его делегат `SampleBufferRelay`.
nonisolated enum CaptureSessionLogic {
    /// Настройки `AVCaptureAudioDataOutput.audioSettings` — Float32 PCM на целевой частоте
    /// дискретизации ASR-движка.
    ///
    /// Намеренно **без `AVNumberOfChannelsKey`**: детерминированный замер `AVAudioConverter` на
    /// stereo→mono даёт `L=1.0, R=0.0 → 1.0` и `L=0.0, R=1.0 → 0.0` — конвертер берёт только
    /// левый канал, а не сводит каналы. Попросить у стереоустройства моно значит рискнуть
    /// получить тишину, если микрофон физически подключён в правый канал. Поэтому у устройства
    /// запрашивается его нативное число каналов, а сведение в моно делает уже существующая и
    /// протестированная `AudioCaptureLogic.downmixToMono` — после `deinterleave` ниже.
    static func audioSettings() -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: AudioCaptureLogic.targetSampleRate
        ]
    }

    /// Разбирает чередующийся буфер (`L R L R …` для стерео, `C1 C2 C3 C1 C2 C3 …` для N
    /// каналов) на отдельные массивы — по одному на канал, в формате, который ожидает
    /// `AudioCaptureLogic.downmixToMono`.
    ///
    /// Хвост, не образующий полного кадра (длина буфера не кратна `channelCount`), молча
    /// отбрасывается, а не приводит к падению или чтению за границей массива — таким хвостом
    /// обрывается последний буфер сессии захвата, и это не повод крешить пайплайн.
    static func deinterleave(_ interleaved: [Float], channelCount: Int) -> [[Float]] {
        guard channelCount > 0 else { return [] }

        let frameCount = interleaved.count / channelCount
        var channels = [[Float]](repeating: [Float](repeating: 0, count: frameCount), count: channelCount)

        for frame in 0..<frameCount {
            let base = frame * channelCount
            for channel in 0..<channelCount {
                channels[channel][frame] = interleaved[base + channel]
            }
        }

        return channels
    }

    /// Сводит чередующийся буфер в моно одним проходом — то, что делает делегат захвата на
    /// каждом пришедшем буфере.
    ///
    /// Результат посэмплово совпадает с `deinterleave` + `AudioCaptureLogic.downmixToMono` (это
    /// закреплено тестом эквивалентности), но не создаёт промежуточных массивов по одному на
    /// канал: делегат вызывается ~95 раз в секунду в real-time контексте, и каждая лишняя
    /// аллокация там — это шанс попасть на блокировку аллокатора, где опоздавшие сэмплы SDK
    /// **молча** отбрасывает (Pitfall 1). Раздельные `deinterleave`/`downmixToMono` остаются:
    /// они и читаются как спецификация этого прохода, и служат эталоном в тесте.
    ///
    /// Хвост, не образующий полного кадра, отбрасывается — ровно как в `deinterleave`, и по
    /// той же причине: таким хвостом обрывается последний буфер сессии, крешить из-за него
    /// пайплайн незачем.
    static func downmixInterleavedToMono(_ interleaved: [Float], channelCount: Int) -> [Float] {
        guard channelCount > 0 else { return [] }

        let frameCount = interleaved.count / channelCount
        guard frameCount > 0 else { return [] }

        let scale = 1 / Float(channelCount)
        var mono = [Float](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            let base = frame * channelCount
            var sum: Float = 0
            for channel in 0..<channelCount {
                sum += interleaved[base + channel]
            }
            mono[frame] = sum * scale
        }
        return mono
    }

    /// Причина, по которой сессию нельзя запускать, — или `nil`, если можно.
    ///
    /// Проверяются оба конца конвейера, а не только вход. Сессия без `AVCaptureDeviceInput`
    /// стартует успешно и не отдаёт ни одного буфера; сессия без `AVCaptureAudioDataOutput` —
    /// ровно так же, потому что отдавать буферы попросту некому. Оба случая выглядят как
    /// молчащий человек и обязаны быть явным отказом, а не тишиной.
    static func startFailureReason(hasInput: Bool, hasOutput: Bool) -> String? {
        if !hasInput { return "no audio input device is available" }
        if !hasOutput { return "capture session has no audio output attached" }
        return nil
    }

    /// Проверяет формат входа ДО подключения к устройству — переиспользует
    /// `AudioCaptureLogic.validateInputFormat`, чтобы правило «нулевая частота или ноль каналов
    /// недопустимы» (Pitfall 12) не расходилось между двумя бэкендами захвата.
    static func validate(sampleRate: Double, channelCount: Int) throws {
        try AudioCaptureLogic.validateInputFormat(sampleRate: sampleRate, channelCount: channelCount)
    }
}
