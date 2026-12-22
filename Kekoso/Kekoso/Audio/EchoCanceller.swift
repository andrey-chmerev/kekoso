//
//  EchoCanceller.swift
//  Kekoso
//

import AVFoundation
import Foundation
import os

/// Чистка микрофонной дорожки от эха динамиков перед распознаванием.
///
/// Протоколом наружу по правилу проекта: координатор записи знает только, что дорожку можно
/// попробовать почистить, а чем именно — встречается в единственной точке сборки.
nonisolated protocol EchoCancelling: Sendable {
    /// Пишет очищенную копию микрофонной дорожки и возвращает путь к ней.
    ///
    /// - Returns: путь к очищенной дорожке или `nil`, если чистка не понадобилась (эха нет —
    ///   человек был в наушниках) либо не удалась. И то и другое означает для вызывающего одно и
    ///   то же: распознавать нужно исходную дорожку.
    func removeEcho(microphone: URL, reference: URL, output: URL) -> URL?
}

/// Эхоподавитель поверх записанных дорожек.
///
/// Весь ввод-вывод собран здесь, а обе содержательные части — поиск задержки
/// (`EchoAlignmentLogic`) и вычитание (`EchoSuppressionLogic`) — лежат чистыми функциями рядом и
/// проверяются тестами на синтетических сигналах, без файлов и без живого звука.
nonisolated struct AcousticEchoCanceller: EchoCancelling {
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "echo-cancellation")

    /// Частота, на которой идёт обработка.
    ///
    /// Та же, в которой работает распознавание: поднимать выше незачем — результат всё равно
    /// доедет до модели ресемплированным в 16 кГц, а объём вычислений вырос бы втрое.
    static let processingSampleRate: Double = 16000

    /// Предел длительности, за которым чистка не выполняется.
    ///
    /// Обе дорожки распаковываются в память целиком: двухчасовой разговор — это 128 МБ на
    /// дорожку, и это потолок, который приложение может себе позволить, не рискуя вытеснить
    /// модель распознавания из памяти. Более длинная запись просто распознаётся как есть — с
    /// текстовым отсевом эха, который работал и до этой чистки.
    static let maximumDuration: TimeInterval = 2 * 3600

    func removeEcho(microphone: URL, reference: URL, output: URL) -> URL? {
        guard let microphoneSamples = decode(microphone), let referenceSamples = decode(reference) else {
            return nil
        }

        guard let delay = EchoAlignmentLogic.delay(
            microphone: microphoneSamples,
            reference: referenceSamples,
            sampleRate: Self.processingSampleRate
        ) else {
            // Штатный исход, а не ошибка: в наушниках микрофон динамиков не слышит, эха нет, и
            // чистить нечего. Обработать дорожку «на всякий случай» здесь было бы вредно —
            // подавитель без эха на входе может только испортить чистый голос.
            logger.info("эхо в микрофонной дорожке не обнаружено — чистка не требуется")
            return nil
        }

        let cleaned = EchoSuppressionLogic.suppress(
            microphone: microphoneSamples,
            reference: referenceSamples,
            delay: delay
        )

        guard write(cleaned, to: output) else {
            logger.error("не удалось записать очищенную дорожку")
            return nil
        }

        let milliseconds = Int(Double(delay) / Self.processingSampleRate * 1000)
        logger.info("эхо подавлено, задержка \(milliseconds) мс")
        return output
    }

    // MARK: - Ввод-вывод

    /// Декодирует дорожку в моно 16 кГц.
    private func decode(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }

        let sourceFormat = file.processingFormat
        let duration = Double(file.length) / sourceFormat.sampleRate
        guard duration > 0, duration <= Self.maximumDuration else { return nil }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.processingSampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else { return nil }

        let inputCapacity: AVAudioFrameCount = 16384
        let ratio = Self.processingSampleRate / sourceFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(inputCapacity) * ratio) + 1024

        var samples: [Float] = []
        samples.reserveCapacity(Int(duration * Self.processingSampleRate) + Int(Self.processingSampleRate))

        while true {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
                return nil
            }

            var conversionError: NSError?
            let status = converter.convert(to: buffer, error: &conversionError) { _, outStatus in
                guard let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: inputCapacity),
                      (try? file.read(into: input)) != nil,
                      input.frameLength > 0 else {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outStatus.pointee = .haveData
                return input
            }

            append(buffer, to: &samples)

            switch status {
            case .haveData:
                continue
            case .endOfStream, .inputRanDry:
                return samples
            case .error:
                return nil
            @unknown default:
                return samples
            }
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer, to samples: inout [Float]) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    /// Пишет очищенную дорожку тем же кодеком и битрейтом, что и исходные.
    private func write(_ samples: [Float], to url: URL) -> Bool {
        guard !samples.isEmpty else { return false }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.processingSampleRate,
            channels: 1,
            interleaved: false
        ) else { return false }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Self.processingSampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000
        ]

        // Прежняя очищенная дорожка удаляется: повторное распознавание чистит запись заново, а
        // дописывать в существующий файл `AVAudioFile` не станет.
        try? FileManager.default.removeItem(at: url)

        do {
            // Ссылка обнуляется явно, а не по выходу из области: `AVAudioFile` дописывает
            // заголовок контейнера MP4 только при освобождении, и до этого момента на диске
            // лежит файл, который не открывает никто — ровно тот дефект, что стоил поля
            // 2026-08-29 (см. `TrackWriter.close`).
            var file: AVAudioFile? = try AVAudioFile(forWriting: url, settings: settings)

            let chunk = 16384
            var offset = 0
            while offset < samples.count {
                let count = min(chunk, samples.count - offset)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                      let channel = buffer.floatChannelData?[0] else {
                    file = nil
                    return false
                }

                buffer.frameLength = AVAudioFrameCount(count)
                samples.withUnsafeBufferPointer { source in
                    guard let base = source.baseAddress else { return }
                    channel.update(from: base + offset, count: count)
                }

                try file?.write(from: buffer)
                offset += count
            }

            file = nil
            return true
        } catch {
            logger.error("запись очищенной дорожки не удалась: \(String(describing: error))")
            return false
        }
    }
}
