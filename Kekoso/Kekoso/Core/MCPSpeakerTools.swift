import Foundation
import KekosoMCPKit

@MainActor
struct MCPSpeakerTools: MCPToolHandling {
    let preferences: AppPreferences
    let confirmations: MCPConfirmationQueue?
    let coordinator: () -> CallRecordingCoordinator?

    private var allowed: Bool {
        preferences.mcpEnabled && preferences.mcpHistoryAccess && preferences.mcpSpeakerAccess
    }

    private var denied: MCPToolOutcome {
        .denied(.disabled("Enable history and speaker management in Kekoso → MCP."))
    }

    func canHandle(tool: String) -> Bool {
        MCPToolCatalogue.speakerTools.contains { $0.name == tool }
    }

    func run(
        _ request: MCPWireRequest, progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        guard allowed, !Task.isCancelled else { return denied }
        guard let calls = coordinator(), let library = calls.voiceLibrary,
              let args = request.arguments.object else { return invalid }
        do {
            if request.tool == "speakers_list", args.isEmpty { return result(library, call: nil) }
            if request.tool == "speaker_forget" { return forget(args, library: library) }
            guard let raw = args["recording_id"]?.string, let id = UUID(uuidString: raw) else { return invalid }
            try await perform(request.tool, args: args, id: id, calls: calls)
            guard allowed, !Task.isCancelled else { return denied }
            guard let call = calls.recordings.first(where: { $0.id == id }) else { return invalid }
            return result(library, call: call)
        } catch {
            guard allowed, !Task.isCancelled else { return denied }
            return .failed(MCPToolError((error as? VoiceError)?.localizedDescription ?? "Speaker operation failed."))
        }
    }

    private func perform(_ tool: String, args: [String: MCPValue], id: UUID,
                         calls: CallRecordingCoordinator) async throws {
        switch tool {
        case "speakers_list" where args.count == 1: break
        case "speakers_analyze" where args.count == 1:
            try await calls.separateSpeakers(id, permitted: { allowed })
        case "speaker_assign":
            guard Set(args.keys).isSubset(of: ["recording_id", "speaker", "name", "remember"]),
                  let speaker = args["speaker"]?.int, speaker > 0, let name = args["name"]?.string,
                  args["remember"] == nil || args["remember"]?.bool != nil else { throw VoiceError.unavailable }
            try await calls.assignSpeaker(speaker, in: id, name: name,
                                          remember: args["remember"]?.bool ?? false, permitted: { allowed })
        default: throw VoiceError.unavailable
        }
    }

    private func forget(_ args: [String: MCPValue], library: VoiceLibrary) -> MCPToolOutcome {
        guard args.count == 1, let raw = args["id"]?.string, let id = UUID(uuidString: raw),
              let voice = library.profiles.first(where: { $0.id == id }), let confirmations else { return invalid }
        let ticket = confirmations.submitVoiceRemoval(id: id, name: voice.name, valid: {
            allowed && library.profiles.contains(where: { $0.id == id })
        }, remove: { try library.forget(id) })
        guard confirmations.status(of: ticket.id) == .pending else { return invalid }
        return .awaitingConfirmation(id: ticket.id, summary: ticket.summary)
    }

    private var invalid: MCPToolOutcome {
        .failed(MCPToolError("Check the recording UUID and speaker number with speakers_list."))
    }

    private func result(_ library: VoiceLibrary, call: CallRecording?) -> MCPToolOutcome {
        var fields: [String: MCPValue] = [
            "profiles": .array(library.profiles.map {
                .object(["name": .string($0.name), "id": .string($0.id.uuidString)])
            })
        ]
        if let call {
            let groups = Dictionary(grouping: call.lines.filter { $0.track == .system }, by: \.speaker)
            fields["recording_id"] = .string(call.id.uuidString)
            fields["speakers"] = .array(groups.keys.compactMap { $0 }.sorted().map { number in
                let lines = groups[number] ?? []
                let examples = lines.sorted { $0.text.count > $1.text.count }.prefix(2)
                return .object([
                    "speaker": .int(number), "lines": .int(lines.count),
                    "name": lines.first?.speakerName.map(MCPValue.string) ?? .null,
                    "examples": .array(examples.map {
                        .object(["text": .string(String($0.text.prefix(180))), "startTime": .double($0.startTime)])
                    })
                ])
            })
        }
        let payload = MCPValue.object(fields)
        guard let data = try? MCPValue.encoder.encode(payload), let text = String(data: data, encoding: .utf8)
        else { return invalid }
        return .text(text, structured: payload)
    }
}
