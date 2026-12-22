import SwiftUI

extension RewriteTrace {
    var elapsedLabel: String {
        let duration = Duration.seconds(seconds)
        return duration.formatted(.units(allowed: [.seconds], width: .abbreviated,
                                         fractionalPart: .show(length: 1)).locale(Localized.locale))
    }
}

struct DictationProfileCaption: View {
    let profile: DictationProfileLabel
    var elapsed: String?

    var body: some View {
        HStack(spacing: 5) {
            if profile.provider != nil {
                Image(systemName: "sparkles")
                    .foregroundStyle(KekosoTheme.accent)
                    .accessibilityHidden(true)
            }
            Text(verbatim: profile.name)
                .fontWeight(.semibold)
                .truncationMode(.middle)
            if let provider = profile.provider {
                Text(verbatim: "· " + provider)
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
            }
            if let elapsed {
                Text(verbatim: "· " + elapsed)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

struct DictationStatusView: View {
    let feedback: DictationFeedback
    let profile: DictationProfileLabel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String {
        switch feedback {
        case .listening, .transcribing: Localized.text("Transcribing…")
        case .editing: Localized.text("Applying profile…")
        case .pasting: Localized.text("Pasting…")
        case .finished(false, _): Localized.text("Not pasted")
        case .finished(true, let trace):
            if let trace {
                if trace.succeeded {
                    Localized.text("Processed and pasted")
                } else {
                    Localized.text("Original pasted")
                }
            } else {
                Localized.text("Pasted")
            }
        }
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                if case .finished(let pasted, let trace) = feedback {
                    let warning = !pasted || trace?.succeeded == false
                    Image(systemName: warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(warning ? KekosoTheme.warning : KekosoTheme.success)
                        .accessibilityHidden(true)
                } else if reduceMotion {
                    Image(systemName: "hourglass").accessibilityHidden(true)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(verbatim: title).font(.system(size: 14, weight: .semibold))
            }
            if let profile {
                if case .finished(_, let trace) = feedback {
                    DictationProfileCaption(profile: profile, elapsed: trace?.elapsedLabel)
                    if trace?.succeeded == false {
                        Text("AI editing failed").font(.caption).foregroundStyle(KekosoTheme.warning)
                    }
                } else {
                    DictationProfileCaption(profile: profile)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
