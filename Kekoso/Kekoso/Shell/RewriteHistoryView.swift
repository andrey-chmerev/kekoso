import SwiftUI

/// Сравниваем только по запросу. Ограничиваем худший случай для длинных и полностью
/// переписанных текстов: оригинал и результат всё равно можно прочитать целиком.
nonisolated struct RewriteChanges: Equatable {
    let removed: Set<Int>
    let added: Set<Int>

    init?(original: String, result: String) {
        guard original.utf8.count + result.utf8.count <= 16_384 else { return nil }
        let before = Array(original)
        let after = Array(result)
        guard before.count * after.count <= 2_000_000 else { return nil }
        let changes = after.difference(from: before)
        removed = Set(changes.removals.compactMap {
            if case .remove(let offset, _, _) = $0 { return offset }
            return nil
        })
        added = Set(changes.insertions.compactMap {
            if case .insert(let offset, _, _) = $0 { return offset }
            return nil
        })
    }
}

struct RewriteHistoryView: View {
    let record: TranscriptRecord
    @State private var expanded = false
    @State private var changes: RewriteChanges?

    private var metadata: String {
        guard let trace = record.rewrite else { return Localized.text("AI processed") }
        let model = trace.model.isEmpty ? Localized.text("CLI default") : trace.model
        let usesCLI = RewriteProvider(rawValue: trace.provider)?.usesCLI == true
        let effort = trace.effort ?? (usesCLI ? Localized.text("Auto") : Localized.text("Off"))
        return [trace.profile, trace.provider, model, effort, trace.elapsedLabel].joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let failed = record.rewrite?.succeeded == false
            Label {
                Text(verbatim: metadata).foregroundStyle(KekosoTheme.textSecondary)
            } icon: {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "sparkles")
                    .foregroundStyle(failed ? KekosoTheme.warning : KekosoTheme.blue)
            }
            .font(.system(size: 12, weight: .medium))
            .help("Reasoning effort")
            .fixedSize(horizontal: false, vertical: true)

            passage(record.text, offsets: changes?.added, addition: true)

            if failed {
                Text("AI editing failed. Using the original text.")
                    .foregroundStyle(KekosoTheme.warning)
                    .font(.system(size: 12))
            } else if let original = record.originalText {
                if original == record.text {
                    Text("No changes needed")
                        .foregroundStyle(KekosoTheme.textSecondary)
                        .font(.system(size: 12))
                } else {
                    DisclosureGroup("Original", isExpanded: $expanded) {
                        passage(original, offsets: changes?.removed, addition: false)
                            .padding(.top, 4)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .onChange(of: expanded) {
                        changes = expanded ? RewriteChanges(original: original, result: record.text) : nil
                    }
                }
            }
        }
    }

    private func passage(_ text: String, offsets: Set<Int>?, addition: Bool) -> some View {
        Group {
            if let offsets, !offsets.isEmpty {
                Text(highlight(text, offsets: offsets, addition: addition))
            } else {
                Text(verbatim: text)
            }
        }
        .font(.system(size: 13))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func highlight(_ text: String, offsets: Set<Int>, addition: Bool) -> AttributedString {
        var result = AttributedString()
        let characters = Array(text)
        var start = 0
        while start < characters.count {
            let marked = offsets.contains(start)
            var end = start + 1
            while end < characters.count && offsets.contains(end) == marked { end += 1 }
            var run = AttributedString(String(characters[start..<end]))
            if marked {
                run.backgroundColor = (addition ? KekosoTheme.success : KekosoTheme.danger).opacity(0.25)
                if addition {
                    run.underlineStyle = .single
                    run.font = .system(size: 13, weight: .bold)
                } else {
                    run.strikethroughStyle = .single
                }
            }
            result.append(run)
            start = end
        }
        return result
    }
}
