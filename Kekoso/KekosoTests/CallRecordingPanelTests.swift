//
//  CallRecordingPanelTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты индикации старта записи созвона.
///
/// Ради чего она заведена: между нажатием и первым сэмплом Core Audio поднимает устройство, и на
/// Bluetooth-гарнитуре это занимает секунды — полем 2026-08-29 первый сэмпл пришёл через 12,3 с.
/// Всё это время приложение показывало, что запись идёт, а она не шла: сказанное в эти секунды в
/// запись не попало. Панель обязана показывать «подключаюсь», пока сэмплов нет.
@MainActor
@Suite("Индикация старта записи созвона")
struct CallRecordingPanelTests {
    /// Захват, которым управляет тест: сам решает, когда «пришёл первый сэмпл».
    private final class StubCapture: SystemAudioCapture, @unchecked Sendable {
        var microphoneDeviceUID: String?
        var onSystemAudioSilent: (() -> Void)?
        var onSystemAudioResumed: (() -> Void)?
        var onTrackLost: ((RecordingTrack) -> Void)?
        var onCaptureBegan: ((TimeInterval) -> Void)?
        var onStorageExhausted: (() -> Void)?
        var onUnexpectedFinish: ((String) -> Void)?
        var levelProvider: () -> Float = { 0.5 }
        private(set) var isRecording = false
        var failsToStart = false
        var finishesWithoutResult = false

        func start(id: UUID, trackURL: @escaping (RecordingTrack) -> URL) throws -> CallRecordingSession {
            if failsToStart { throw CocoaError(.fileWriteUnknown) }
            isRecording = true
            return CallRecordingSession(
                id: id,
                startedAt: Date(),
                layout: ProcessTapLogic.layout(systemChannelCount: 2, microphoneChannelCount: 1),
                sampleRate: 24_000
            )
        }

        func stop() -> CallRecordingResult? {
            isRecording = false
            if finishesWithoutResult { return nil }
            return CallRecordingResult(id: UUID(), startedAt: Date(), duration: 1, trackURLs: [:])
        }

        func cancel() { isRecording = false }
    }

    /// Панель, запоминающая, что и для кого ей показали.
    private final class SpyPanel: RecordingPanelPresenting {
        private(set) var callPhases: [RecordingPanelPhase] = []
        private(set) var dictationPhases: [RecordingPanelPhase] = []
        private(set) var hideCount = 0

        func show(phase: RecordingPanelPhase) { dictationPhases.append(phase) }
        func showCall(phase: RecordingPanelPhase, level: @escaping () -> Float) { callPhases.append(phase) }
        func hide() { hideCount += 1 }
        func showProcessing() {}
        func showNotice(_ text: String) {}
    }

    private final class SpyIndicator: CallRecordingIndicatorPresenting {
        var isVisible = false
        var showCount = 0
        func show() { isVisible = true; showCount += 1 }
        func hide() { isVisible = false }
    }

    private func makeScratch() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kekoso-call-panel-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeCoordinator(
        in directory: URL,
        capture: StubCapture,
        panel: SpyPanel,
        indicator: SpyIndicator? = nil,
        isDictating: @escaping () -> Bool = { false }
    ) -> CallRecordingCoordinator {
        CallRecordingCoordinator(
            capture: capture,
            store: RecordingStore(rootURL: directory.appendingPathComponent("Recordings", isDirectory: true)),
            queue: TranscriptionQueue(
                transcriber: StubTranscriber(text: "hello"),
                transcriptStore: FileTranscriptStore(
                    fileURL: directory.appendingPathComponent("transcripts.jsonl")
                ),
                queueStore: TranscriptionQueueStore(fileURL: directory.appendingPathComponent("queue.json")),
                mediaStorage: TemporaryMediaStorage(baseDirectory: directory.appendingPathComponent("tmp"))
            ),
            panel: panel,
            indicator: indicator,
            isDictating: isDictating
        )
    }

    @Test("Панель ведёт человека через старт: подключение, запись, исчезновение")
    func panelFollowsTheStart() async {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = StubCapture()
        let panel = SpyPanel()
        let coordinator = makeCoordinator(in: directory, capture: capture, panel: panel)

        coordinator.start()
        // Пока сэмплов нет, обещать запись нельзя: сказанное сейчас в неё не попадёт.
        #expect(panel.callPhases == [.connecting])
        #expect(panel.dictationPhases.isEmpty)

        capture.onCaptureBegan?(0.4)
        await Task.yield()
        #expect(panel.callPhases == [.connecting, .recording])
        // Быстрый старт человека не беспокоит.
        #expect(coordinator.notice == nil)

        coordinator.stop()
        #expect(panel.hideCount == 1)
    }

    @Test("Долгий подъём устройства объясняется человеку числом секунд")
    func longDelayIsReported() async {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = StubCapture()
        let coordinator = makeCoordinator(in: directory, capture: capture, panel: SpyPanel())

        coordinator.start()
        capture.onCaptureBegan?(12.3)
        await Task.yield()
        // Остановка обязательна: она снимает отложенное скрытие панели. Оставленная задача
        // пережила бы тест и две секунды крутилась бы фоном в общем прогоне.
        coordinator.stop()

        #expect(coordinator.notice?.contains("12") == true)
    }

    @Test("Живую диктовку созвон не перебивает: панель занята более срочной работой")
    func dictationKeepsThePanel() async {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = StubCapture()
        let panel = SpyPanel()
        let coordinator = makeCoordinator(in: directory, capture: capture, panel: panel, isDictating: { true })

        coordinator.start()
        capture.onCaptureBegan?(3)
        await Task.yield()
        coordinator.stop()

        #expect(panel.callPhases.isEmpty)
        #expect(panel.hideCount == 0)
    }

    @Test("Пушистик появляется после первого звука, даже если панель занята диктовкой")
    func mascotFollowsActualCapture() async {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = StubCapture()
        let indicator = SpyIndicator()
        let coordinator = makeCoordinator(
            in: directory, capture: capture, panel: SpyPanel(), indicator: indicator, isDictating: { true }
        )
        coordinator.start()
        #expect(!indicator.isVisible)
        capture.onCaptureBegan?(0.2)
        for _ in 0..<10 { await Task.yield() }
        #expect(indicator.isVisible)
        coordinator.stop()
        #expect(!indicator.isVisible)
    }

    @Test("Неожиданное завершение убирает пушистика и краткую панель")
    func unexpectedFinishHidesMascot() async {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = StubCapture()
        let panel = SpyPanel()
        let indicator = SpyIndicator()
        let coordinator = makeCoordinator(in: directory, capture: capture, panel: panel, indicator: indicator)
        coordinator.start()
        capture.onCaptureBegan?(0.2)
        for _ in 0..<10 { await Task.yield() }
        #expect(indicator.isVisible)
        let hidesBeforeFinish = panel.hideCount
        capture.onUnexpectedFinish?("Устройство отключено")
        for _ in 0..<10 { await Task.yield() }
        #expect(!indicator.isVisible)
        #expect(!coordinator.isRecording)
        #expect(panel.hideCount == hidesBeforeFinish + 1)
    }

    @Test("Поздний колбэк старта после остановки не воскрешает индикатор")
    func lateStartIsIgnored() async {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = StubCapture()
        let indicator = SpyIndicator()
        let coordinator = makeCoordinator(in: directory, capture: capture, panel: SpyPanel(), indicator: indicator)
        coordinator.start()
        coordinator.stop()
        capture.onCaptureBegan?(0.2)
        for _ in 0..<10 { await Task.yield() }
        #expect(!indicator.isVisible)
        #expect(indicator.showCount == 0)
    }

    @Test("Провал старта не показывает пушистика и оставляет захват выключенным")
    func failedStartHasNoMascot() {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = StubCapture()
        capture.failsToStart = true
        let indicator = SpyIndicator()
        let coordinator = makeCoordinator(in: directory, capture: capture, panel: SpyPanel(), indicator: indicator)
        coordinator.start()
        #expect(indicator.showCount == 0)
        #expect(!indicator.isVisible)
        #expect(!capture.isRecording)
        #expect(!coordinator.isRecording)
    }

    @Test("Конец места и уже завершившийся захват убирают индикатор")
    func storageExhaustedHidesMascot() async {
        let directory = makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = StubCapture()
        capture.finishesWithoutResult = true
        let indicator = SpyIndicator()
        let coordinator = makeCoordinator(in: directory, capture: capture, panel: SpyPanel(), indicator: indicator)
        coordinator.start()
        capture.onCaptureBegan?(0.2)
        for _ in 0..<10 { await Task.yield() }
        #expect(indicator.isVisible)
        capture.onStorageExhausted?()
        for _ in 0..<10 { await Task.yield() }
        #expect(!indicator.isVisible)
        #expect(!coordinator.isRecording)
    }
}
