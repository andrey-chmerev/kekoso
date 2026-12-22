import SwiftUI

/// Команды записи и предпросмотра дублируют действия окна для доступа с клавиатуры.
struct CallRecordingCommands: Commands {
    let coordinator: CallRecordingCoordinator?
    let preview: () -> Void

    var body: some Commands {
        if let coordinator {
            RecordingsCommands(coordinator: coordinator)
        }
        CommandGroup(after: .toolbar) {
            Button("Preview recording mascot", action: preview)
        }
    }
}
