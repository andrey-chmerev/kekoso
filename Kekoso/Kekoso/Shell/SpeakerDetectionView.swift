import SwiftUI

/// В обоих разделах управляем одной настройкой очереди, даже пока модель загружается.
struct SpeakerDetectionView: View {
    @ObservedObject var detection: SpeakerDetection

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Separate speakers").font(.headline).foregroundStyle(Color.primary)
                if let message = detection.message {
                    Text(message).foregroundStyle(KekosoTheme.danger)
                } else if detection.installing {
                    Text("Downloading…")
                } else if !detection.installed && detection.enabled {
                    Text("First use downloads a 22 MB model. Audio stays on this Mac.")
                } else if detection.processing {
                    Text("Identifying speakers…")
                } else {
                    Text("Calls, audio and video · On this Mac")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if detection.installing {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
            Toggle("Separate speakers", isOn: Binding(get: { detection.enabled }, set: detection.setEnabled))
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(16)
        .kekosoBlock()
    }
}

struct SpeakerTranscriptView: View {
    @Environment(\.dismiss) private var dismiss
    let record: FileTranscriptRecord

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Transcript").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                Text(verbatim: record.dialogue)
                    .textSelection(.enabled)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24)
        .frame(width: 560, height: 440)
        .background(KekosoTheme.windowBackground)
    }
}
