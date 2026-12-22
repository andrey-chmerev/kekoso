//
//  MediaProbeChannelTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Тест на тихую потерю канала (Pitfall 2, OQ1, R30): стереофайл, где сигнал есть только в
/// одном канале, не должен выглядеть как тишина.
///
/// Настоящий движок распознавания (FluidAudio) сюда не линкуется — `KekosoTests` его не
/// подключает, — поэтому здесь проверяется только предпосылка: `MediaProbe` обязан видеть
/// энергию по каждому каналу раздельно, а не только суммарно. Живой прогон через движок и
/// проверка того, что речь из «немого» канала действительно доходит до расшифровки (AC27), а
/// таймкоды на швах окон верны (AC29) — вынесены в ручную процедуру
/// `docs/specs/files-and-links/integrity-check.md`.
@Suite("Проверка каналов MediaProbe (OQ1)")
struct MediaProbeChannelTests {
    private enum FixtureError: Error {
        case missingChannelData
    }

    // MARK: - Временный каталог

    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaProbeChannelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: - Фикстура

    /// Пишет стереофайл, где сигнал есть только в одном канале — второй остаётся полной
    /// тишиной (все сэмплы — 0). Именно такая фикстура ловит тихую потерю канала: сведение в
    /// моно усреднением дало бы половинную амплитуду сигнала, а не ноль, но здесь проверяется
    /// более ранний шаг — видит ли `MediaProbe` энергию по каналам раздельно вообще.
    private func writeSingleChannelSignalFixture(
        at url: URL,
        signalChannel: Int,
        sampleRate: Double = 44_100,
        duration: TimeInterval = 1.0
    ) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw FixtureError.missingChannelData
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw FixtureError.missingChannelData
        }
        buffer.frameLength = frameCount
        guard let data = buffer.floatChannelData?[signalChannel] else {
            throw FixtureError.missingChannelData
        }
        for frame in 0..<Int(frameCount) {
            data[frame] = Float(sin(Double(frame) * 0.05)) * 0.4
        }
        try file.write(from: buffer)
    }

    // MARK: - Тесты

    @Test("сигнал только в правом канале не считается тишиной")
    func rightChannelOnlySignalIsNotSilence() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("right-only.caf")
        try writeSingleChannelSignalFixture(at: url, signalChannel: 1)

        let energies = try MediaProbe.channelEnergies(url: url)

        #expect(energies.count == 2)
        #expect(energies[0] < 0.001)
        #expect(energies[1] > 0.01)
    }

    @Test("сигнал только в левом канале виден отдельно от правого (симметричная проверка)")
    func leftChannelOnlySignalIsNotSilence() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("left-only.caf")
        try writeSingleChannelSignalFixture(at: url, signalChannel: 0)

        let energies = try MediaProbe.channelEnergies(url: url)

        #expect(energies.count == 2)
        #expect(energies[0] > 0.01)
        #expect(energies[1] < 0.001)
    }
}
