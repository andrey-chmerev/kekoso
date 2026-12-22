import Foundation

extension CallRecordingCoordinator {
    var voiceLibrary: VoiceLibrary? { speakerDetection?.voices }

    func identified(_ lines: [CallTranscriptLine], for id: UUID) -> [CallTranscriptLine] {
        guard let detection = speakerDetection, let profiles = voiceLibrary?.profiles,
              !profiles.isEmpty else { return lines }
        let samples = VoiceMatching.samples(lines: lines, intervals: detection.recentIntervals(for: id))
        let matches = VoiceMatching.matches(samples, profiles: profiles)
        return lines.map { line in
            guard line.track == .system, let number = line.speaker, let voice = matches[number] else { return line }
            var named = line
            named.speakerName = voice.name
            named.voiceID = voice.id
            return named
        }
    }

    /// Повторно используем уже проверенную микрофонную дорожку. Второй проход
    /// эхоподавления мог бы удалить настоящую реплику у границы двух голосов.
    func separateSpeakers(_ id: UUID, permitted: () -> Bool = { true }) async throws {
        let original = try editableRecording(id)
        guard !original.lines.contains(where: { $0.speaker != nil }),
              let detection = speakerDetection else { throw VoiceError.unavailable }
        try beginAnalysis(id)
        defer { speakerWork = nil }
        let url = store.trackURL(for: id, track: .system)
        let transcript = try await Self.savedTranscript(url, store: queue.transcriptStore)
        guard permitted() else { throw VoiceError.unavailable }
        let intervals = try await detection.intervals(for: id, url: url)
        let result = SpeakerLogic.attributed(transcript, intervals: intervals)
        let system = CallTranscriptMergeLogic.merge(microphone: [], system: result.segments.map(\.stored))
        guard system.contains(where: { $0.speaker != nil }) else { throw VoiceError.insufficient }
        let oldText = original.lines.filter { $0.track == .system }.map(\.text).joined()
        let newText = system.map(\.text).joined()
        guard oldText.filter({ !$0.isWhitespace }) == newText.filter({ !$0.isWhitespace }) else {
            throw VoiceError.noTiming
        }
        let mic = original.lines.filter { $0.track == .microphone }
        var updated = original
        updated.lines = (identified(system, for: id) + mic).sorted { $0.startTime < $1.startTime }
        try Task.checkCancellation()
        guard permitted() else { throw VoiceError.unavailable }
        try saveSpeakers(updated, replacing: original)
    }

    private nonisolated static func savedTranscript(
        _ url: URL, store: FileTranscriptStoring
    ) async throws -> Transcript {
        guard let record = try store.latest(for: .file(path: url.path)),
              !record.segments.isEmpty else { throw VoiceError.noTiming }
        return Transcript(text: record.text, segments: record.segments.map {
            Segment(text: $0.text, startTime: $0.startTime, endTime: $0.endTime)
        })
    }

    func assignSpeaker(_ number: Int, in id: UUID, name: String, remember: Bool,
                       permitted: () -> Bool = { true }) async throws {
        let original = try editableRecording(id)
        guard original.lines.contains(where: { $0.track == .system && $0.speaker == number }),
              let library = voiceLibrary, let detection = speakerDetection else { throw VoiceError.unavailable }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count <= 80, !clean.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !clean.contains(where: \.isNewline), !remember || !clean.isEmpty else { throw VoiceError.invalidName }
        var profile: RememberedVoice?
        if remember {
            try beginAnalysis(id)
            defer { speakerWork = nil }
            let intervals = try await detection.intervals(for: id, url: store.trackURL(for: id, track: .system))
            let samples = VoiceMatching.samples(lines: original.lines, intervals: intervals)
            guard let vector = samples[number] else { throw VoiceError.insufficient }
            profile = RememberedVoice(id: UUID(), name: clean, vector: vector, recordingID: id, speaker: number)
        }
        try Task.checkCancellation()
        guard permitted() else { throw VoiceError.unavailable }
        var updated = original
        for index in updated.lines.indices where updated.lines[index].speaker == number &&
            updated.lines[index].track == .system {
            updated.lines[index].speakerName = clean.isEmpty ? nil : clean
            updated.lines[index].voiceID = profile?.id
        }
        let previous = library.profiles
        if let profile { try library.remember(profile) }
        do {
            try saveSpeakers(updated, replacing: original)
        } catch {
            if profile != nil { try library.persist(previous) }
            throw error
        }
    }

    private func editableRecording(_ id: UUID) throws -> CallRecording {
        guard let recording = recordings.first(where: { $0.id == id }), recording.state == .ready,
              speakerWork != id else { throw VoiceError.unavailable }
        return recording
    }

    private func beginAnalysis(_ id: UUID) throws {
        guard speakerWork == nil, !isRecording, queue.runningJobID == nil else { throw VoiceError.busy }
        speakerWork = id
    }

    private func saveSpeakers(_ updated: CallRecording, replacing original: CallRecording) throws {
        guard let index = recordings.firstIndex(where: { $0.id == updated.id }),
              recordings[index] == original,
              try store.read(id: updated.id) == original else {
            throw VoiceError.unavailable
        }
        try store.save(updated)
        recordings[index] = updated
    }
}
