//
//  ProcessTapRecorder+Writing.swift
//  Kekoso
//

import AVFoundation
import AudioToolbox
import os
import CoreAudio
import Foundation

/// Запись дорожек на диск по ходу созвона.
///
/// **Почему на диск, а не в память, как у диктовки.** Диктовка копит `[Float]` и отдаёт массив
/// на остановке — для реплики в две секунды это правильно. Час созвона в том же виде — 230 МБ на
/// дорожку, и любое падение уносит весь разговор. Здесь сэмплы уходят в файл по мере поступления,
/// поэтому запись переживает и нехватку памяти, и аварийное завершение приложения.
///
/// **Разделение труда между потоками.** В колбэке ввода-вывода Core Audio делается только
/// дешёвое: раскладка каналов и копирование в очередь на запись. Кодирование AAC и обращение к
/// файловой системе уходят на свою очередь — по тому же закону, что действует в
/// `SampleBufferRelay`: опоздавший аудиопоток теряет сэмплы молча, без единой ошибки.
nonisolated extension ProcessTapRecorder {
    /// Поднимает файлы дорожек и запускает ввод-вывод на агрегате.
    ///
    /// Именно `AudioDeviceStart` заставляет систему спросить разрешение на запись системного
    /// звука: создание тапа само по себе не спрашивает ничего (research.md Pitfall 1). До этого
    /// момента диалога человек не увидит.
    func beginWriting(for recording: ActiveRecording) throws {
        let writers = try makeWriters(for: recording)
        recording.writers = writers
        recording.trackURLs = writers.mapValues(\.url)

        try startIO(for: recording)
    }

    /// Вешает колбэк ввода-вывода на текущий агрегат записи и запускает его.
    ///
    /// Отдельным методом, потому что вызывается дважды: на старте записи и после пересборки
    /// агрегата при смене устройства вывода (`ProcessTapRecorder+Recovery`). Дублировать эти
    /// двадцать строк во втором месте значило бы однажды поправить только одно из них.
    func startIO(for recording: ActiveRecording) throws {
        let generation = UUID()
        let deviceID = recording.resources.aggregateID
        let status = AudioDeviceCreateIOProcIDWithBlock(
            &recording.resources.ioProcID,
            deviceID,
            ioQueue
        ) { [weak self, weak recording] _, inputData, _, _, _ in
            guard let recording, recording.enabledIO == generation else { return }
            self?.handleIO(inputData: inputData, recording: recording)
        }

        guard status == noErr, let ioProcID = recording.resources.ioProcID else {
            throw SystemAudioCaptureError.ioStartFailed(status: status)
        }

        ioQueue.sync { recording.enabledIO = generation }
        let startStatus = AudioDeviceStart(deviceID, ioProcID)
        guard startStatus == noErr else {
            ioQueue.sync { recording.enabledIO = nil }
            throw SystemAudioCaptureError.ioStartFailed(status: startStatus)
        }
    }

    /// Создаёт файл на каждую дорожку, у которой есть каналы.
    ///
    /// Дорожки без каналов (микрофона нет вовсе) файла не получают: пустой файл на диске выглядел
    /// бы как «микрофон записан, но там тишина», а это другой диагноз.
    private func makeWriters(for recording: ActiveRecording) throws -> [RecordingTrack: TrackWriter] {
        var writers: [RecordingTrack: TrackWriter] = [:]
        let layout = recording.session.layout

        let channelCounts: [RecordingTrack: Int] = [
            .system: layout.systemChannelCount,
            .microphone: layout.microphoneChannelCount
        ]

        for (track, channels) in channelCounts where channels > 0 {
            let url = recording.trackURL(track)
            do {
                writers[track] = try TrackWriter(url: url, sampleRate: recording.session.sampleRate)
            } catch {
                writers.values.forEach { $0.close() }
                throw SystemAudioCaptureError.fileCreationFailed(String(describing: error))
            }
        }

        guard !writers.isEmpty else {
            throw SystemAudioCaptureError.fileCreationFailed("no channels to record")
        }
        return writers
    }

    /// Колбэк ввода-вывода. Всё, что здесь делается, обязано быть дешёвым: опоздавший обработчик
    /// не получает ошибку — система просто выбрасывает сэмплы, которые он не успел забрать.
    private func handleIO(inputData: UnsafePointer<AudioBufferList>, recording: ActiveRecording) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        let tracks = extractTracks(from: buffers, layout: recording.session.layout)

        // Первый сэмпл — настоящее начало записи. Всё, что человек сказал до него, не записано,
        // и знать об этом он должен от приложения, а не по пропаже начала разговора.
        if !tracks.system.isEmpty || !tracks.microphone.isEmpty {
            noteFirstBuffer(for: recording)
        }

        if !tracks.system.isEmpty {
            noteSystemSignal(AudioCaptureLogic.containsLiveSignal(tracks.system), for: recording)
            updateLevel(AudioCaptureLogic.peakLevel(tracks.system))
        }

        for (track, samples) in [(RecordingTrack.system, tracks.system), (.microphone, tracks.microphone)]
        where !samples.isEmpty {
            recording.writers[track]?.enqueue(samples)
        }

        runPeriodicChecks(for: recording)
    }

    /// Раскладывает пришедшее по дорожкам — обеими возможными формами буферов агрегата.
    private func extractTracks(
        from buffers: UnsafeMutableAudioBufferListPointer,
        layout: AggregateChannelLayout
    ) -> (system: [Float], microphone: [Float]) {
        switch RecordingWriteLogic.routing(bufferCount: buffers.count) {
        case .separateBuffers:
            // Подустройства пришли раздельно — кто из них кто, решает раскладка, а не порядок:
            // агрегат ставит микрофон перед тапом, и обратное допущение меняло стороны разговора
            // местами.
            let indices = RecordingWriteLogic.bufferIndices(
                bufferChannelCounts: buffers.map { Int($0.mNumberChannels) },
                layout: layout
            )
            let system = indices.system.map { mono(from: buffers[$0]) } ?? []
            let microphone = indices.microphone.map { mono(from: buffers[$0]) } ?? []
            return (system, microphone)

        case .interleaved:
            guard let first = buffers.first else { return ([], []) }
            return ProcessTapLogic.split(interleaved: samples(of: first), layout: layout)
        }
    }

    /// Сводит один буфер в моно.
    private func mono(from buffer: AudioBuffer) -> [Float] {
        let channels = Int(buffer.mNumberChannels)
        guard channels > 0 else { return [] }
        let flat = samples(of: buffer)
        guard channels > 1 else { return flat }
        return CaptureSessionLogic.downmixInterleavedToMono(flat, channelCount: channels)
    }

    private func samples(of buffer: AudioBuffer) -> [Float] {
        guard let data = buffer.mData else { return [] }
        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count))
    }
}
