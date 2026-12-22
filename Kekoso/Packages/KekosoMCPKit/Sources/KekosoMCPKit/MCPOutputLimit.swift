//
//  MCPOutputLimit.swift
//  KekosoMCPKit
//

import Foundation

/// Shapes `transcribe_file` output so a long transcript is never lost silently.
///
/// Claude Code enforces `MAX_MCP_OUTPUT_TOKENS` (25,000 tokens by default): a tool result past
/// that threshold is "persisted to disk and replaced with a file reference" by the client
/// itself, not by this server. The agent then holds a bare file reference and has no way to
/// tell what was cut, because the truncation happened silently on the client side, outside
/// this tool's own response. A one-hour transcript blows past 25k tokens on every run, so this
/// is not an edge case for `transcribe_file` — it is the common case.
///
/// The fix raises the ceiling instead of hiding behind it: a tool response can carry
/// `_meta["anthropic/maxResultSizeChars"]` to ask the client for a larger budget, up to a
/// documented client maximum of `maxCharacters`. That covers the overwhelming majority of
/// transcripts outright. For the rest — a transcript longer than even that raised ceiling —
/// `shape` produces its own honest truncation instead of leaving the client's silent one to
/// happen: a leading slice of the text, an explicit marker that says so, and the path to the
/// full transcript, which `FileTranscriptStore` already writes to disk before this tool ever
/// returns. No second storage mechanism is introduced — the path just travels to where the
/// agent can find it.
///
/// Rejected alternative: pagination (return a chunk plus a cursor, let the agent call again for
/// the rest). It solves the same problem but forces N tool round-trips where a single file path
/// already gets the agent everything in one call — and the agent almost never needs the whole
/// text again once it has extracted what it was asked to extract.
public nonisolated enum MCPOutputLimit {
    /// Ceiling in characters — the documented client maximum for
    /// `_meta["anthropic/maxResultSizeChars"]`. Below it, text travels whole; above it, `shape`
    /// truncates itself rather than let the client do so without telling the agent.
    public static let maxCharacters = 500_000

    /// Result of shaping: `text` is always safe to hand to the client as the tool's textual
    /// content; `structuredContent` is `nil` when nothing was cut, and otherwise carries the
    /// same facts as machine-readable fields for a caller that does not parse prose.
    public struct Shaped: Sendable, Equatable {
        public let text: String
        public let structuredContent: MCPValue?
    }

    /// Shapes `text` for the `transcribe_file` response.
    ///
    /// - Parameters:
    ///   - text: the full transcript, however long.
    ///   - transcriptPath: path to the file `FileTranscriptStore` already wrote this transcript
    ///     to, if it has been saved by the time this is called. `nil` is a legitimate state
    ///     (nothing to point the agent at yet), and it still gets an honest truncation marker
    ///     rather than a silent cut.
    /// - Returns: the shaped result. `text.count <= maxCharacters` (comparing whole characters,
    ///   i.e. grapheme clusters, so a multi-scalar emoji or flag is never split mid-grapheme)
    ///   passes `text` through unchanged with no `structuredContent`. Longer text is cut at
    ///   `maxCharacters` **characters**, not bytes or Unicode scalars, so the cut always lands
    ///   on a grapheme boundary and never breaks a composed emoji or an already-valid UTF-8
    ///   sequence into invalid pieces.
    public static func shape(text: String, transcriptPath: String?) -> Shaped {
        let totalLength = text.count
        guard totalLength > maxCharacters else {
            return Shaped(text: text, structuredContent: nil)
        }

        let head = String(text.prefix(maxCharacters))
        let notice = noticeText(shownLength: maxCharacters, totalLength: totalLength, transcriptPath: transcriptPath)

        var fields: [String: MCPValue] = [
            "truncated": .bool(true),
            "shownLength": .int(maxCharacters),
            "originalLength": .int(totalLength)
        ]
        if let transcriptPath {
            fields["transcriptPath"] = .string(transcriptPath)
        }

        return Shaped(text: head + notice, structuredContent: .object(fields))
    }

    private static func noticeText(shownLength: Int, totalLength: Int, transcriptPath: String?) -> String {
        let base = "\n\n[TRUNCATED: showing first \(shownLength) of \(totalLength) characters.]"
        guard let transcriptPath else {
            return base + " Full transcript was not yet saved to disk."
        }
        return base + " Full transcript saved at: \(transcriptPath)"
    }
}
