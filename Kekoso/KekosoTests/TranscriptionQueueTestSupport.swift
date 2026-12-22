//
//  TranscriptionQueueTestSupport.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

// Стенд тестов очереди: временный каталог, звуковая фикстура, собранная очередь и ожидание
// условия вместо угаданной паузы. Вынесен из `TranscriptionQueueTests.swift` отдельным файлом
// по образцу `DictationCoordinatorTestSupport.swift` — сьют остаётся списком проверок, а не
// наполовину стендом.

enum QueueFixtureError: Error {
    case missingTrack
}

// MARK: - Окружение теста

func makeScratchDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("TranscriptionQueueTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

/// Короткий валидный несжатый аудиофайл — `MediaProbe` реальная, а не подставная, поэтому
/// нужен файл, который она реально откроет. Длительность нарочно маленькая — тесты быстрые.
func writeAudioFixture(at url: URL, duration: TimeInterval = 0.05) throws {
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else {
        throw QueueFixtureError.missingTrack
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frameCount = AVAudioFrameCount(44_100 * duration)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
        throw QueueFixtureError.missingTrack
    }
    buffer.frameLength = frameCount
    if let data = buffer.floatChannelData?[0] {
        for frame in 0..<Int(frameCount) {
            data[frame] = Float(sin(Double(frame) * 0.05)) * 0.4
        }
    }
    try file.write(from: buffer)
}

struct QueueTestEnvironment {
    let queue: TranscriptionQueue
    let transcriptStore: FileTranscriptStore
}

func makeEnvironment(directory: URL, transcriber: FileTranscribing) -> QueueTestEnvironment {
    let transcriptStore = FileTranscriptStore(fileURL: directory.appendingPathComponent("file-transcripts.jsonl"))
    let queueStore = TranscriptionQueueStore(fileURL: directory.appendingPathComponent("transcription-queue.json"))
    let mediaStorage = TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media"))
    let queue = TranscriptionQueue(
        transcriber: transcriber,
        transcriptStore: transcriptStore,
        queueStore: queueStore,
        mediaStorage: mediaStorage
    )
    return QueueTestEnvironment(queue: queue, transcriptStore: transcriptStore)
}

/// Опрашивает условие вместо фиксированной задержки — устойчиво к разной скорости машины,
/// в отличие от `Task.sleep` на угаданное число миллисекунд (анти-паттерн проекта).
/// Ждёт условие и по умолчанию **проваливает тест**, если оно так и не наступило.
///
/// Молчаливый выход по таймауту (как было) хуже, чем провал: тест шёл дальше с
/// невыполненным условием и падал позже, на совсем другой проверке — «файла нет» вместо
/// «задача не дошла до нужного состояния». Под общим прогоном, где сьютов сотня, прежние
/// две-три секунды перестали быть надёжным запасом, и сьют флейкал именно так.
///
/// Таймаут щедрый намеренно: он страховка от зависания, а не мера скорости. Тест, который
/// уложился, не ждёт ни одной лишней миллисекунды — цикл выходит по условию.
///
/// Поднят с десяти секунд до двадцати пяти 2026-08-29, когда в наборе появились тесты
/// эхоподавления: они считают спектры многосекундных записей в отладочной сборке, занимают все
/// ядра на несколько секунд, и очередь под ними перестала укладываться в прежний запас. Это
/// по-прежнему запас на медленную машину, а не ожидаемое время работы.
///
/// `mustHappen: false` — обратная роль той же функции: подождать и убедиться, что событие
/// НЕ произошло (задача не стартовала под диктовку). Там таймаут короткий и его истечение
/// и есть ожидаемый исход, поэтому провала быть не должно.
func waitUntil(
    timeout: TimeInterval = 25,
    mustHappen: Bool = true,
    _ description: String = "условие",
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        try? await Task.sleep(nanoseconds: 3_000_000)
    }
    if mustHappen, !condition() {
        Issue.record(
            "\(description) не наступило за \(timeout) с — дальше тест проверял бы не то, что задумано",
            sourceLocation: sourceLocation
        )
    }
}
