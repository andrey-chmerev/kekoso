//
//  TrackWriterTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Тесты записи дорожки в файл.
///
/// Появились по полевой проверке 2026-08-29. Запись прошла, оба файла оказались на диске нужного
/// размера — и **ни один из них не открывался**: `AudioFileOpenURL failed`, в разделе «Neither
/// track could be transcribed». Причина: `AVAudioFile` дописывает заголовок и индекс контейнера
/// MP4 только при своём освобождении, а `close()` лишь дожидался очереди записи, не отпуская
/// файл. Тесты этого не видели — ни один из них не пытался **прочитать** записанное.
///
/// Для ADTS дополнительно проверяем чтение до закрытия, как при аварийной остановке.
@Suite("Запись дорожки в файл (TrackWriter)")
struct TrackWriterTests {
    private let sampleRate: Double = 48000

    private func makeScratch() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kekoso-track-writer-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Секунда синуса — не тишина: нулевые сэмплы кодек может сжать так, что дефект контейнера
    /// проявится иначе.
    private func tone(seconds: Double) -> [Float] {
        let count = Int(sampleRate * seconds)
        return (0..<count).map { index in
            Float(sin(2 * Double.pi * 440 * Double(index) / sampleRate)) * 0.5
        }
    }

    @Test("Закрытая дорожка открывается обратно и содержит записанное")
    func closedTrackIsReadable() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("system.m4a")

        let writer = try TrackWriter(url: url, sampleRate: sampleRate)
        writer.enqueue(tone(seconds: 0.5))
        writer.enqueue(tone(seconds: 0.5))
        writer.close()

        // Ровно то, что было сломано: файл существовал, весил сколько надо и не открывался.
        let file = try AVAudioFile(forReading: url)
        #expect(file.length > 0)
        #expect(file.fileFormat.sampleRate == sampleRate)

        let seconds = Double(file.length) / file.fileFormat.sampleRate
        #expect(seconds > 0.8)
    }

    @Test("Файл дорожки лежит ровно там, куда его просили положить")
    func trackIsWrittenWhereAsked() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("microphone.m4a")

        let writer = try TrackWriter(url: url, sampleRate: sampleRate)
        writer.enqueue(tone(seconds: 0.2))
        writer.close()

        #expect(writer.url == url)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Повторное закрытие безопасно — остановка может прийти дважды")
    func closingTwiceIsHarmless() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("system.m4a")

        let writer = try TrackWriter(url: url, sampleRate: sampleRate)
        writer.enqueue(tone(seconds: 0.2))
        writer.close()
        writer.close()

        #expect(throws: Never.self) { _ = try AVAudioFile(forReading: url) }
    }

    @Test("Запись после закрытия ничего не портит — файл остаётся читаемым")
    func writingAfterCloseDoesNotCorruptTheFile() throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("system.m4a")

        let writer = try TrackWriter(url: url, sampleRate: sampleRate)
        writer.enqueue(tone(seconds: 0.3))
        writer.close()

        // Опоздавший буфер из аудиопотока: остановка и колбэк ввода-вывода идут на разных
        // потоках, и такой порядок реален.
        writer.enqueue(tone(seconds: 0.3))

        let file = try AVAudioFile(forReading: url)
        #expect(file.length > 0)
    }

    @Test("Снимок без close() и с оборванным хвостом декодируется без изменения исходника")
    func interruptedStream() async throws {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("live.aac")
        let writer = try TrackWriter(url: url, sampleRate: sampleRate)
        defer { writer.close() }
        for _ in 0..<6 { writer.enqueue(tone(seconds: 1)) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if let file = try? AVAudioFile(forReading: url), Double(file.length) > 5 * sampleRate { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let copy = directory.appendingPathComponent("snapshot.aac")
        var bytes = try Data(contentsOf: url)
        try #require(bytes.count > 100)
        bytes.removeLast(1)
        try bytes.write(to: copy)
        let missing = directory.appendingPathComponent("empty.aac")
        try Data([0xff, 0xf9]).write(to: missing)
        let audio = await InterruptedCallAudio.recover([.system: copy, .microphone: missing])
        #expect(audio.tracks.count == 1)
        #expect(audio.duration > 4)
        let recovered = try #require(audio.tracks[.system])
        #expect(recovered != copy)
        #expect(try Data(contentsOf: copy) == bytes)
        #expect(try InterruptedCallAudio.completePackets(in: recovered) == recovered)
        let samples = try #require(AudioFileDecoder.decode(recovered))
        #expect(samples.count > 4 * 16000)
        #expect(samples.contains { abs($0) > 0.01 })
        #expect(!writer.hasFailed)
    }
}
