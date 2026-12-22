import Foundation

/// Снимок на начало фразы. Смена профиля в меню относится только к следующей записи.
@MainActor
final class RewriteSession {
    let mode: DictationMode
    let rewriter: any DictationRewriting
    private var task: Task<String, Error>?

    init(mode: DictationMode, rewriter: any DictationRewriting) {
        self.mode = mode
        self.rewriter = rewriter
    }

    func run(_ text: String) async throws -> String {
        let work = Task { [mode, rewriter] in try await rewriter.rewrite(text, mode: mode) }
        task = work
        defer { task = nil }
        return try await work.value
    }

    func cancel() { task?.cancel() }
}

extension DictationCoordinator {
    func processAndDeliver(_ text: String, session: Int, duration: TimeInterval?) async {
        let (edited, trace) = await rewriteIfNeeded(text, session: session)
        guard activeSession == session else { return }
        let plan = await translateIfNeeded(text: text, session: session)
        guard activeSession == session else { return }

        // Панель ещё в `.processing` — сообщение об исходе перевода едет через `announce`.
        if let notice = plan?.notice {
            announce(notice)
        }

        let record = TranscriptRecord(
            text: plan?.text ?? edited ?? text,
            duration: duration,
            originalText: plan?.originalText ?? (edited == nil ? nil : text),
            translation: plan?.trace,
            rewrite: trace
        )
        await deliver(record, session: session)
    }

    private func rewriteIfNeeded(_ text: String, session: Int) async -> (String?, RewriteTrace?) {
        guard let rewriteSession else { return (nil, nil) }
        panel.updateDictation(.editing)
        let start = ProcessInfo.processInfo.systemUptime
        let result: String?
        do {
            result = try await rewriteSession.run(text)
        } catch {
            if activeSession == session {
                announce(Localized.text("AI editing failed. Using the original text."))
            }
            result = nil
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        return (result, RewriteTrace(mode: rewriteSession.mode, seconds: elapsed, succeeded: result != nil))
    }
}
