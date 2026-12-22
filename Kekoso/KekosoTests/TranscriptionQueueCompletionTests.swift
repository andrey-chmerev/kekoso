//
//  TranscriptionQueueCompletionTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Обратный канал завершения задачи очереди (Task 22) — `enqueue(_:language:completion:)`.
/// Заведён ради MCP-инструмента `transcribe_file`: он обязан дождаться исхода и вернуть текст
/// агенту, не опрашивая `@Published jobs`.
///
/// Отдельный файл, а не блок в `TranscriptionQueueTests` — тем же приёмом и по той же причине,
/// что и `TranscriptionQueueDictationTests` (см. её doc-комментарий): тот сьют уже стоит у
/// верхней границы `type_body_length`. Хелперы окружения продублированы намеренно — общий
/// стенд `TranscriptionQueueTestSupport.swift` не заводит `AppState`, а часть сценариев здесь
/// (пауза ради диктовки) без него не собрать; заводить общий стенд ради шести тестов дороже,
/// чем повторить полтора десятка строк.
@Suite("Обратный канал очереди (TranscriptionQueue.enqueue completion)")
struct TranscriptionQueueCompletionTests {
    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscriptionQueueCompletionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Короткий валидный несжатый аудиофайл — `MediaProbe` в очереди настоящая, ей нужен файл,
    /// который она реально откроет (тем же приёмом, что и в остальных сьютах очереди).
    private func writeAudioFixture(at url: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else {
            Issue.record("не удалось собрать формат фикстуры")
            return
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(44_100 * 0.05)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            Issue.record("не удалось собрать буфер фикстуры")
            return
        }
        buffer.frameLength = frameCount
        if let data = buffer.floatChannelData?[0] {
            for frame in 0..<Int(frameCount) {
                data[frame] = Float(sin(Double(frame) * 0.05)) * 0.4
            }
        }
        try file.write(from: buffer)
    }

    private func makeQueue(
        directory: URL,
        transcriber: FileTranscribing,
        appState: AppState? = nil,
        completionResultsCapacity: Int = TranscriptionQueue.defaultCompletionResultsCapacity
    ) -> TranscriptionQueue {
        TranscriptionQueue(
            transcriber: transcriber,
            transcriptStore: FileTranscriptStore(fileURL: directory.appendingPathComponent("transcripts.jsonl")),
            queueStore: TranscriptionQueueStore(fileURL: directory.appendingPathComponent("queue.json")),
            mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp-media")),
            appState: appState,
            completionResultsCapacity: completionResultsCapacity
        )
    }

    /// Ждёт условие вместо фиксированной паузы — тем же приёмом, что и в остальных сьютах очереди.
    private func waitUntil(
        // 25, как у общего `waitUntil` в `TranscriptionQueueTestSupport`: под полным
        // прогоном (двести с лишним сьютов параллельно) десяти секунд задаче очереди
        // хватало не всегда, и сьют падал по таймауту, а не по существу.
        timeout: TimeInterval = 25,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 3_000_000)
        }
        if !condition() {
            Issue.record("условие не наступило за \(timeout) с", sourceLocation: sourceLocation)
        }
    }

    // MARK: - Совместимость

    @Test("постановка с каналом получает finished с распознанным текстом после успеха")
    func enqueueWithCompletionReceivesFinishedTranscript() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("success.caf")
        try writeAudioFixture(at: url)
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(text: "готовый текст"))

        var received: TranscriptionCompletion?
        guard let job = queue.enqueue(.file(url), completion: { outcome in received = outcome }) else {
            Issue.record("дубль не ожидался")
            return
        }

        await waitUntil { received != nil }
        guard case .finished(let transcript) = received else {
            Issue.record("ожидался finished, получено \(String(describing: received))")
            return
        }
        #expect(transcript.text == "готовый текст")
        #expect(queue.jobs.first { $0.id == job.id }?.state == .done)
    }

    // MARK: - Дубль

    @Test("повторная постановка уже готового источника отвечает через канал уже готовой расшифровкой")
    func duplicateOfFinishedSourceReceivesCachedTranscript() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("dup-done.caf")
        try writeAudioFixture(at: url)
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(text: "текст готов"))

        guard let first = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == first.id }?.state == .done }

        var received: TranscriptionCompletion?
        let duplicate = queue.enqueue(.file(url)) { outcome in received = outcome }

        #expect(duplicate == nil, "дубль не должен добавлять вторую задачу")
        #expect(queue.jobs.count == 1)
        guard case .finished(let transcript) = received else {
            Issue.record("ожидался finished для уже готового источника, получено \(String(describing: received))")
            return
        }
        #expect(transcript.text == "текст готов")
    }

    @Test("повторная постановка ещё выполняющегося источника отвечает явным duplicate, а не молчанием")
    func duplicateOfInProgressSourceReceivesExplicitDuplicate() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("dup-active.caf")
        try writeAudioFixture(at: url)
        let gate = CompletionGate()
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(gate: gate))

        guard let first = queue.enqueue(.file(url)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == first.id }?.state.isActive == true }

        var received: TranscriptionCompletion?
        let duplicate = queue.enqueue(.file(url)) { outcome in received = outcome }

        #expect(duplicate == nil)
        #expect(received == .duplicate, "не молчание и не готовый результат — исходная задача ещё не завершилась")

        await gate.open()
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == first.id }?.state == .done }
    }

    // MARK: - Диктовка

    @Test("вытеснение диктовкой доезжает до канала как waitingForDictation, а не как cancelled")
    func dictationPreemptionReachesChannelAsWaiting() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("dictation.caf")
        try writeAudioFixture(at: url)
        let gate = CompletionGate()
        let appState = AppState()
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(gate: gate), appState: appState)

        var receivedOutcomes: [TranscriptionCompletion] = []
        guard let job = queue.enqueue(.file(url), completion: { outcome in receivedOutcomes.append(outcome) }) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state.isActive == true }

        appState.recordingState = .recording
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state == .waiting }
        await waitUntil { receivedOutcomes.contains(.waitingForDictation) }
        #expect(receivedOutcomes == [.waitingForDictation], "пауза не должна закрывать канал")

        appState.recordingState = .idle
        await gate.open()
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == job.id }?.state == .done }
        await waitUntil { receivedOutcomes.count == 2 }
        guard case .finished = receivedOutcomes.last else {
            Issue.record("после паузы канал обязан получить терминальный исход")
            return
        }
    }

    // MARK: - Память (REV-3 / REV-22)

    /// REV-3 бесплатно решала эта же схема эвикции блокировкой "по одному лишь порядку
    /// постановки" — но REV-22 нашла, чем это платит: эвикция не глядела, жива ли задача в
    /// `jobs`, и вышибала кеш живой, ещё не убранной строки. Реальный предел на рост
    /// `completionResults` теперь даёт не слепая эвикция (см. следующий тест — она сознательно
    /// отступает перед живой задачей), а обычная уборка строк — `remove(_:)`/`removeFinished()`
    /// уже снимают кеш вместе со строкой (см. их тела в `TranscriptionQueue.swift`).
    @Test("уборка завершённых строк (Clear finished) снимает кеш их результатов вместе с ними")
    func removingFinishedJobsClearsTheirCachedCompletionsToo() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capacity = 3
        let urlCount = capacity + 2
        let urls = (0..<urlCount).map { directory.appendingPathComponent("no-channel-\($0).caf") }
        for url in urls {
            try writeAudioFixture(at: url)
        }
        let queue = makeQueue(
            directory: directory,
            transcriber: GatedTranscriber(text: "без канала"),
            completionResultsCapacity: capacity
        )

        var lastJobID: UUID?
        for url in urls {
            guard let job = queue.enqueue(.file(url)) else {
                Issue.record("дубль не ожидался")
                return
            }
            lastJobID = job.id
        }

        guard let lastJobID else {
            Issue.record("постановка не удалась")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == lastJobID }?.state == .done }
        #expect(queue.jobs.allSatisfy { $0.state == .done })

        queue.removeFinished()

        #expect(queue.jobs.isEmpty, "все строки были терминальны — «Clear finished» обязан снять их все")
        #expect(
            queue.completionResults.isEmpty,
            "кеш результатов обязан опустеть вместе со строками — иначе рост оставался бы неограниченным"
        )
    }

    /// REV-22: `evictOldestCompletionResultsIfNeeded` пополняла список кандидатов на вытеснение
    /// строго по порядку постановки, не глядя, ушла ли задача из `jobs`. Задача, которая осталась
    /// в списке (человек не убрал строку — обычное дело для наблюдения за папкой), лишалась кеша
    /// первой же волной посторонних задач сверх `completionResultsCapacity`; повторный запрос по
    /// тому же источнику видел задачу в `jobs` (`isDuplicate` не создавал вторую строку), но не
    /// находил её результат в `completionResults`, и получал вечный `.duplicate` вместо
    /// расшифровки. Тест воспроизводит именно этот сценарий: результат первой задачи обязан
    /// пережить приток задач, кратно превышающий `completionResultsCapacity`, пока сама задача
    /// остаётся в `jobs`.
    @Test("результат задачи, оставшейся в списке, переживает вытеснение сверх лимита другими задачами")
    func finishedJobStillInListIsNotEvictedByCapacityChurn() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capacity = 3
        let firstURL = directory.appendingPathComponent("first-source.caf")
        try writeAudioFixture(at: firstURL)
        let queue = makeQueue(
            directory: directory,
            transcriber: GatedTranscriber(text: "первый источник"),
            completionResultsCapacity: capacity
        )

        guard let first = queue.enqueue(.file(firstURL)) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == first.id }?.state == .done }

        // Больше задач, чем `completionResultsCapacity`, проходят через очередь следом — так же,
        // как несколько сотен файлов из наблюдаемой папки проходят следом за одним, распознанным
        // раньше остальных. Ни одна из них не убирается из `jobs` — обычное дело, когда человек
        // не открывал раздел Transcribe, чтобы нажать «Clear finished».
        let churnURLs = (0..<(capacity + 2)).map { directory.appendingPathComponent("churn-\($0).caf") }
        for url in churnURLs {
            try writeAudioFixture(at: url)
        }
        var lastChurnJobID: UUID?
        for url in churnURLs {
            guard let job = queue.enqueue(.file(url)) else {
                Issue.record("дубль не ожидался")
                return
            }
            lastChurnJobID = job.id
        }
        guard let lastChurnJobID else {
            Issue.record("постановка не удалась")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == lastChurnJobID }?.state == .done }
        #expect(queue.jobs.allSatisfy { $0.state == .done })

        // Повторный запрос по тому же источнику — точка, где REV-22 наблюдалась снаружи (MCP
        // `transcribe_file` получал бы вечное «уже обрабатывается»): без канала дубль либо
        // молчит, либо отвечает `.duplicate`, поэтому здесь передаётся канал, чтобы честно
        // получить исход.
        var received: TranscriptionCompletion?
        let duplicate = queue.enqueue(.file(firstURL)) { outcome in received = outcome }

        #expect(duplicate == nil, "источник уже в jobs — вторая строка не создаётся")
        guard case .finished(let transcript) = received else {
            let describedOutcome = String(describing: received)
            Issue.record("ожидался finished с кешированной расшифровкой первой задачи, получено \(describedOutcome)")
            return
        }
        #expect(transcript.text == "первый источник")
    }

    // MARK: - Отмена

    @Test("отмена активной задачи закрывает канал значением cancelled")
    func cancellingActiveJobClosesChannelWithCancelled() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("cancel-active.caf")
        try writeAudioFixture(at: url)
        let gate = CompletionGate()
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(gate: gate))

        var received: TranscriptionCompletion?
        guard let job = queue.enqueue(.file(url), completion: { outcome in received = outcome }) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == job.id }?.state.isActive == true }

        queue.cancel(job.id)

        await waitUntil { received != nil }
        #expect(received == .cancelled)
        #expect(queue.jobs.first { $0.id == job.id }?.state == .cancelled)
    }

    @Test("отмена ожидающей задачи тоже закрывает канал значением cancelled")
    func cancellingWaitingJobClosesChannelWithCancelled() async throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("first.caf")
        let secondURL = directory.appendingPathComponent("second.caf")
        try writeAudioFixture(at: firstURL)
        try writeAudioFixture(at: secondURL)
        let gate = CompletionGate()
        let queue = makeQueue(directory: directory, transcriber: GatedTranscriber(gate: gate))

        guard let first = queue.enqueue(.file(firstURL)) else {
            Issue.record("дубль не ожидался")
            return
        }
        var received: TranscriptionCompletion?
        guard let second = queue.enqueue(.file(secondURL), completion: { outcome in received = outcome }) else {
            Issue.record("дубль не ожидался")
            return
        }
        await waitUntil { queue.jobs.first { $0.id == first.id }?.state.isActive == true }
        #expect(queue.jobs.first { $0.id == second.id }?.state == .waiting)

        queue.cancel(second.id)

        #expect(received == .cancelled)
        #expect(queue.jobs.first { $0.id == second.id }?.state == .cancelled)

        await gate.open()
        await waitUntil(timeout: 15) { queue.jobs.first { $0.id == first.id }?.state == .done }
    }
}

// MARK: - Вспомогательное

private extension JobState {
    var isActive: Bool {
        switch self {
        case .preparing, .running: return true
        case .waiting, .done, .failed, .cancelled: return false
        }
    }
}

/// Держит распознавание на паузе, пока тест не вызовет `open()` — тем же приёмом, что и
/// `DictationGate`/`Gate` в остальных сьютах очереди, отдельным типом ради изоляции файлов.
private actor CompletionGate {
    private(set) var opened = false
    func open() { opened = true }
}

/// Минимальный `FileTranscribing`: без гейта завершается сразу с заданным текстом, с гейтом —
/// ждёт `open()`, проверяя отмену `Task` каждые 4 мс (тот же цикл, что у `GatedTranscriber` в
/// `TranscriptionQueueDictationTests`).
private final class GatedTranscriber: FileTranscribing, @unchecked Sendable {
    let gate: CompletionGate?
    let text: String

    init(gate: CompletionGate? = nil, text: String = "стенограмма") {
        self.gate = gate
        self.text = text
    }

    func transcribe(
        fileAt url: URL,
        language: ASRLanguage?,
        progress: @escaping (Double) -> Void
    ) async throws -> Transcript {
        if let gate {
            while await !gate.opened {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 4_000_000)
            }
        }
        try Task.checkCancellation()
        return Transcript(text: text, segments: [])
    }
}
