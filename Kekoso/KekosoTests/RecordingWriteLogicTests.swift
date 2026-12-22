//
//  RecordingWriteLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты решений записи на диск: как раскладывать буферы агрегата и когда останавливаться
/// из-за нехватки места.
///
/// Раскладка проверяется тестом именно потому, что форма буферов у агрегата заранее не известна
/// и на живом железе может оказаться любой из двух: ошибка здесь даёт не падение, а тишину в
/// файле — то, о чём узнаёшь последним.
@Suite("Решения записи дорожек (RecordingWriteLogic)")
struct RecordingWriteLogicTests {
    @Test("Два буфера и больше — подустройства пришли раздельно")
    func multipleBuffersMeanSeparateTracks() {
        #expect(RecordingWriteLogic.routing(bufferCount: 2) == .separateBuffers)
        #expect(RecordingWriteLogic.routing(bufferCount: 3) == .separateBuffers)
    }

    @Test("Один буфер — чередующиеся каналы")
    func singleBufferIsInterleaved() {
        #expect(RecordingWriteLogic.routing(bufferCount: 1) == .interleaved)
    }

    @Test("Пустой список буферов не роняет разбор — раскладка даст пустые дорожки")
    func zeroBuffersFallsBackToInterleaved() {
        #expect(RecordingWriteLogic.routing(bufferCount: 0) == .interleaved)
    }

    @Test("Свободное место спрашивается по расписанию, а не на каждом буфере")
    func freeSpaceIsCheckedOnSchedule() {
        let interval = RecordingWriteLogic.freeSpaceCheckInterval
        #expect(!RecordingWriteLogic.shouldCheckFreeSpace(elapsedSinceLastCheck: 0))
        #expect(!RecordingWriteLogic.shouldCheckFreeSpace(elapsedSinceLastCheck: interval - 0.1))
        #expect(RecordingWriteLogic.shouldCheckFreeSpace(elapsedSinceLastCheck: interval))
    }

    @Test("Запись останавливается, когда места меньше порога")
    func stopsWhenDiskIsNearlyFull() {
        let threshold = RecordingWriteLogic.minimumFreeBytes
        #expect(RecordingWriteLogic.shouldStopForStorage(freeBytes: threshold - 1))
        #expect(RecordingWriteLogic.shouldStopForStorage(freeBytes: 0))
        #expect(!RecordingWriteLogic.shouldStopForStorage(freeBytes: threshold))
        #expect(!RecordingWriteLogic.shouldStopForStorage(freeBytes: threshold * 10))
    }

    @Test("Неизвестное свободное место не считается поводом оборвать созвон")
    func unknownFreeSpaceDoesNotStopRecording() {
        #expect(!RecordingWriteLogic.shouldStopForStorage(freeBytes: nil))
    }

    @Test("Порог оставляет системе воздух, а не подогнан под размер записи")
    func thresholdLeavesHeadroom() {
        // Час созвона в AAC 32 kbps на две дорожки — около 30 МБ. Порог должен быть заметно
        // больше: он про то, чтобы система осталась жива, а не про то, чтобы дописать эту запись.
        #expect(RecordingWriteLogic.minimumFreeBytes > 100 * 1024 * 1024)
    }
}

/// Тесты опознания буферов и приведения частоты — того, что чинит перепутанные стороны разговора
/// и запись, ускоренную сменой устройства.
@Suite("Опознание дорожек и частота (RecordingWriteLogic)")
struct RecordingBufferIdentityTests {
    private let stereoTapMonoMic = ProcessTapLogic.layout(systemChannelCount: 2, microphoneChannelCount: 1)

    @Test("Дорожки опознаются по числу каналов, а не по порядку прибытия")
    func channelCountIdentifiesTracks() {
        let indices = RecordingWriteLogic.bufferIndices(
            bufferChannelCounts: [1, 2],
            layout: stereoTapMonoMic
        )

        #expect(indices.microphone == 0)
        #expect(indices.system == 1)
    }

    @Test("Порядок прибытия не сбивает опознание: тап первым — всё равно тап")
    func reversedArrivalIsStillRecognised() {
        let indices = RecordingWriteLogic.bufferIndices(
            bufferChannelCounts: [2, 1],
            layout: stereoTapMonoMic
        )

        #expect(indices.system == 0)
        #expect(indices.microphone == 1)
    }

    @Test("При одинаковом числе каналов действует порядок описания агрегата: микрофон впереди")
    func equalChannelCountsFallBackToAggregateOrder() {
        let layout = ProcessTapLogic.layout(systemChannelCount: 2, microphoneChannelCount: 2)
        let indices = RecordingWriteLogic.bufferIndices(bufferChannelCounts: [2, 2], layout: layout)

        #expect(indices.microphone == 0)
        #expect(indices.system == 1)
    }

    @Test("Без микрофона единственный буфер — системный")
    func singleSourceIsSystem() {
        let layout = ProcessTapLogic.layout(systemChannelCount: 2, microphoneChannelCount: 0)
        let indices = RecordingWriteLogic.bufferIndices(bufferChannelCounts: [2], layout: layout)

        #expect(indices.system == 0)
        #expect(indices.microphone == nil)
    }

    @Test("Пустой список буферов не даёт ни одной дорожки")
    func noBuffersMeansNoTracks() {
        let indices = RecordingWriteLogic.bufferIndices(bufferChannelCounts: [], layout: stereoTapMonoMic)

        #expect(indices.system == nil)
        #expect(indices.microphone == nil)
    }

    @Test("Совпадающие частоты не трогают сэмплы вовсе")
    func matchingRatesPassThrough() {
        let samples: [Float] = [0, 0.5, 1, 0.5]

        #expect(RecordingWriteLogic.resample(samples, from: 48_000, to: 48_000) == samples)
    }

    @Test("Удвоение частоты удваивает число кадров, сохраняя длительность")
    func upsamplingKeepsDuration() {
        let samples: [Float] = [0, 1, 0, 1]

        let resampled = RecordingWriteLogic.resample(samples, from: 24_000, to: 48_000)

        #expect(resampled.count == 8)
        #expect(resampled[0] == 0)
        // Новый кадр посередине между исходными — их полусумма.
        #expect(abs(resampled[1] - 0.5) < 0.001)
    }

    @Test("Понижение частоты вдвое даёт вдвое меньше кадров")
    func downsamplingHalvesFrames() {
        let samples: [Float] = Array(repeating: 0.25, count: 8)

        let resampled = RecordingWriteLogic.resample(samples, from: 48_000, to: 24_000)

        #expect(resampled.count == 4)
        #expect(resampled.allSatisfy { abs($0 - 0.25) < 0.001 })
    }

    @Test("Негодные частоты не портят поток — сэмплы уходят как есть")
    func invalidRatesArePassedThrough() {
        let samples: [Float] = [0.1, 0.2]

        #expect(RecordingWriteLogic.resample(samples, from: 0, to: 48_000) == samples)
        #expect(RecordingWriteLogic.resample(samples, from: 48_000, to: 0) == samples)
    }
}
