import AVFoundation
import Foundation
import os

/// Запись одной дорожки в файл.
///
/// Кодирование идёт на своей последовательной очереди, а не в аудиопотоке: `AVAudioFile.write`
/// кодирует AAC и ходит в файловую систему — в колбэке реального времени это прямой путь к
/// потерянным сэмплам.
nonisolated final class TrackWriter: @unchecked Sendable {
    let url: URL

    /// В ADTS каждый пакет AAC имеет свой заголовок. Даже если процесс не дойдёт до
    /// close(), все целые пакеты уже можно читать. Дополнительный дескриптор нужен
    /// только для сброса кэша ОС, позицию AVAudioFile он не меняет.
    private let syncHandle: FileHandle
    private var unsyncedFrames = 0
    private var file: AVAudioFile?
    private let format: AVAudioFormat
    private let queue: DispatchQueue

    /// Ошибка записи запоминается, чтобы не сыпать одинаковыми жалобами на каждый буфер:
    /// кончившийся диск даёт отказ на каждой записи подряд.
    ///
    /// Под замком, а не простым `Bool`: пишет его очередь записи, а читают и аудиопоток
    /// (`enqueue`), и владелец записи (`pollTrackHealth`). Тип помечен `@unchecked Sendable`,
    /// поэтому компилятор такую гонку не поймает — её приходится исключать руками (REV-6).
    private let failureFlag = OSAllocatedUnfairLock(initialState: false)

    var hasFailed: Bool { failureFlag.withLock { $0 } }

    /// Частота, с которой сэмплы приходят **сейчас**. Совпадает с частотой файла, пока агрегат
    /// не пересобран на другом устройстве вывода; после пересборки может разойтись, и тогда
    /// поток приводится к частоте файла (`RecordingWriteLogic.resample`).
    ///
    /// Под замком, потому что пишет её очередь жизненного цикла, а читает очередь записи.
    private let sourceRate: OSAllocatedUnfairLock<Double>

    /// Частота, с которой открыт файл: менять её нельзя, файл уже пишется.
    private let fileRate: Double

    init(url: URL, sampleRate: Double) throws {
        self.url = url
        self.fileRate = sampleRate
        self.sourceRate = OSAllocatedUnfairLock(initialState: sampleRate)
        self.queue = DispatchQueue(label: "app.kekoso.Kekoso.call-recording.writer.\(url.lastPathComponent)")

        // 32 kbps моно на дорожку: час созвона — около 15 МБ на каждую. Битрейт выше смысла не
        // имеет — до модели распознавания звук всё равно доезжает ресемплированным в 16 кГц моно
        // (замер по YouTube-дорожкам: 48 против 128 kbps дали 96% пословного сходства).
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000
        ]
        self.file = try AVAudioFile(forWriting: url, settings: settings)

        self.syncHandle = try FileHandle(forWritingTo: url)

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw SystemAudioCaptureError.fileCreationFailed("unsupported sample rate \(sampleRate)")
        }
        self.format = format
    }

    /// Сообщает, на какой частоте пошёл поток после пересборки агрегата.
    ///
    /// Файл остаётся прежним — переоткрыть его посреди разговора значило бы разрезать созвон
    /// надвое; вместо этого приходящие сэмплы приводятся к его частоте.
    func setSourceSampleRate(_ rate: Double) {
        guard rate > 0 else { return }
        sourceRate.withLock { $0 = rate }
    }

    /// Кладёт сэмплы в очередь на запись и немедленно возвращает управление.
    func enqueue(_ samples: [Float]) {
        guard !hasFailed, !samples.isEmpty else { return }

        let incomingRate = sourceRate.withLock { $0 }
        queue.async { [weak self] in
            guard let self, !self.hasFailed, let file = self.file else { return }
            let samples = RecordingWriteLogic.resample(samples, from: incomingRate, to: self.fileRate)
            guard !samples.isEmpty else { return }

            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: self.format,
                frameCapacity: AVAudioFrameCount(samples.count)
            ), let channel = buffer.floatChannelData?[0] else { return }

            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                channel.update(from: base, count: samples.count)
            }

            do {
                try file.write(from: buffer)
                self.unsyncedFrames += samples.count
                if Double(self.unsyncedFrames) >= self.fileRate * 5 {
                    try self.syncHandle.synchronize()
                    self.unsyncedFrames = 0
                }
            } catch {
                // Дальше писать бессмысленно: диск кончился или файл недоступен. Флаг гасит
                // поток жалоб, а остановку записи инициирует владелец по своей проверке места.
                self.failureFlag.withLock { $0 = true }
            }
        }
    }

    /// Дожидаемся очереди и сбрасываем последние пакеты, включая хвост кодека.
    func close() {
        queue.sync {
            guard file != nil else { return }
            file = nil
            do {
                try syncHandle.synchronize()
                try syncHandle.close()
            } catch {
                failureFlag.withLock { $0 = true }
            }
        }
    }
}
