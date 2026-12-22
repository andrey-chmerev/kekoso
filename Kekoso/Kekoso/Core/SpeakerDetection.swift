import Combine
import Foundation

nonisolated protocol SpeakerAnalyzing: Sendable {
    var installed: Bool { get }
    func install() async throws
    func analyze(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [VoiceInterval]
}

/// Один переключатель для файлов и записей. Анализ выполняется последовательно
/// в очереди файлов и никогда не запускается во время захвата звука с микрофона по хоткею.
@MainActor
final class SpeakerDetection: ObservableObject {
    private static let preference = "speakerDetection.enabled"
    private let analyzer: any SpeakerAnalyzing
    private let defaults: UserDefaults
    let voices: VoiceLibrary?
    private var recent: (id: UUID, intervals: [VoiceInterval])?

    @Published private(set) var installed: Bool
    @Published private(set) var enabled: Bool
    @Published private(set) var installing = false
    @Published private(set) var processing = false
    @Published private(set) var message: String?

    init(analyzer: any SpeakerAnalyzing, defaults: UserDefaults, voices: VoiceLibrary? = nil) {
        self.voices = voices
        self.analyzer = analyzer
        self.defaults = defaults
        installed = analyzer.installed
        enabled = defaults.object(forKey: Self.preference) as? Bool ?? true
    }

    /// Установка нужна только при первой непустой расшифровке. Ошибка сети
    /// не меняет выбор пользователя и не мешает сохранить уже распознанную речь.
    private func prepareModel() async throws -> Bool {
        if analyzer.installed {
            installed = true
            return true
        }
        installed = false
        installing = true
        defer { installing = false }
        do {
            try await analyzer.install()
            installed = analyzer.installed
            guard installed else { throw CocoaError(.fileNoSuchFile) }
            return true
        } catch {
            try Task.checkCancellation()
            if enabled { message = Localized.text("Couldn’t download the speaker model. Try again.") }
            return false
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Self.preference)
        message = nil
    }

    func shouldAnalyze(_ source: JobSource) -> Bool {
        if case .recording(_, .microphone, _) = source { return false }
        return enabled
    }

    func recentIntervals(for id: UUID) -> [VoiceInterval] {
        recent?.id == id ? recent?.intervals ?? [] : []
    }

    /// Повторный анализ доступен отдельно от автоматической настройки новых записей.
    func intervals(for id: UUID, url: URL) async throws -> [VoiceInterval] {
        if let recent, recent.id == id { return recent.intervals }
        guard !processing, !installing else { throw VoiceError.busy }
        guard try await prepareModel() else { throw VoiceError.unavailable }
        processing = true
        defer { processing = false }
        let intervals = try await analyzer.analyze(url) { _ in }
        try Task.checkCancellation()
        recent = (id, intervals)
        return intervals
    }

    func process(_ transcript: Transcript, url: URL, recordingID: UUID? = nil,
                 progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript {
        try Task.checkCancellation()
        guard enabled, !transcript.segments.isEmpty else { return transcript }
        message = nil
        guard try await prepareModel() else { return transcript }
        try Task.checkCancellation()
        guard enabled else { return transcript }
        processing = true
        defer { processing = false }
        do {
            let intervals = try await analyzer.analyze(url, progress: progress)
            try Task.checkCancellation()
            if let recordingID { recent = (recordingID, intervals) }
            let result = SpeakerLogic.attributed(transcript, intervals: intervals)
            if result.segments.contains(where: { $0.speaker != nil }) { return result }
        } catch {
            try Task.checkCancellation()
            installed = analyzer.installed
        }
        message = Localized.text("Couldn’t separate speakers. The transcript is still available.")
        return transcript
    }
}

extension TranscriptionQueue {
    /// Запоздавший колбэк распознавания не должен сбросить прогресс второй фазы
    /// или оживить уже закончившееся задание.
    func noteProgress(_ id: UUID, fraction: Double) {
        guard runningJobID == id else { return }
        apply(id) { job in
            guard case .running(let current) = job.state, fraction > current else { return job }
            return TranscriptionQueueLogic.updateRunningProgress(job, progress: min(1, fraction))
        }
    }
}

extension CallRecordingCoordinator {
    var speakerDetection: SpeakerDetection? { queue.speakerDetection }
}

nonisolated extension JobSource {
    var speakerRecordingID: UUID? {
        guard case .recording(let id, .system, _) = self else { return nil }
        return id
    }
}
