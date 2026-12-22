import Combine
import SwiftUI

@MainActor
final class CallRecordingMascotModel: ObservableObject {
    @Published var character: RecordingMascotCharacter = .fluffy
    @Published var isPreview = false
    @Published var isFinishing = false
    @Published var layout = CallRecordingMascotLogic.Layout(
        frame: CGRect(origin: .zero, size: CallRecordingMascotLogic.panelSize),
        notchSize: CGSize(width: 220, height: 38)
    )
}

/// Узкая капсула строго в высоту камеры. Центральная маска оставляет саму камеру чёрной.
struct CallRecordingMascotView: View {
    @ObservedObject var model: CallRecordingMascotModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || model.isFinishing)) { context in
            content(elapsed: context.date.timeIntervalSince(startedAt))
        }
        .frame(width: model.layout.frame.width, height: model.layout.frame.height)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.isPreview
            ? Text("Recording mascot preview")
            : Text("Call recording in progress"))
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private func content(elapsed: TimeInterval) -> some View {
        ZStack {
            surface
            mascotTrack(elapsed: elapsed)
                .offset(x: model.isFinishing && !reduceMotion ? 6 : 0)
                .opacity(model.isFinishing ? 0 : 1)
                .animation(.easeOut(duration: 0.18), value: model.isFinishing)
                .mask {
                    Path { path in
                        for rect in CallRecordingMascotLogic.visibleTracks(in: model.layout) {
                            path.addRect(rect)
                        }
                    }
                }
            status(opacity: CallRecordingMascotLogic.recordingOpacity(elapsed: elapsed, reduceMotion: reduceMotion))
                .opacity(model.isFinishing ? 0 : 1)
                .animation(.easeOut(duration: 0.18), value: model.isFinishing)
                .position(x: model.layout.statusCenterX, y: model.layout.frame.height / 2)
        }
    }

    private var surface: some View {
        let retracts = model.isFinishing && !reduceMotion && model.layout.notchSize.width > 0
        let width = retracts ? model.layout.notchSize.width : model.layout.surfaceWidth
        let center = retracts ? model.layout.frame.width / 2 : model.layout.surfaceWidth / 2
        return Capsule()
            .fill(KekosoTheme.notchBackground)
            .frame(width: width, height: model.layout.frame.height)
            .position(x: center, y: model.layout.frame.height / 2)
            .animation(.easeInOut(duration: 0.32), value: model.isFinishing)
            .opacity(model.isFinishing && (reduceMotion || model.layout.notchSize.width == 0) ? 0 : 1)
            .animation(.easeOut(duration: 0.18), value: model.isFinishing)
    }

    private func mascotTrack(elapsed: TimeInterval) -> some View {
        let pose = CallRecordingMascotLogic.compactPose(
            elapsed: elapsed, reduceMotion: reduceMotion, layout: model.layout, character: model.character
        )
        return RecordingMascotCharacterView(
            character: model.character, size: min(30, model.layout.frame.height - 6),
            elapsed: reduceMotion ? 0 : elapsed, pose: pose
        )
            .position(x: model.layout.frame.width / 2 + pose.horizontal, y: model.layout.frame.height / 2)
    }

    @ViewBuilder
    private func status(opacity: Double) -> some View {
        if model.isPreview {
            Image(systemName: "eye")
                .font(.system(size: 7, weight: .semibold))
                .foregroundStyle(KekosoTheme.onAccent.opacity(0.7))
        } else {
            Circle()
                .fill(KekosoTheme.notchRecordingDot)
                .frame(width: 8, height: 8)
                .opacity(opacity)
        }
    }

}

#Preview("Пушистик в компактной капсуле") {
    CallRecordingMascotView(model: CallRecordingMascotModel())
        .frame(width: 328, height: 38)
}
