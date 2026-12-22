import SwiftUI

/// Та же плитка 78×50, что у темы и окна записи: выбор виден до открытия предпросмотра.
struct RecordingMascotOptionView: View {
    let character: RecordingMascotCharacter
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: 6) {
                RecordingMascotCharacterView(character: character, size: 38)
                    .frame(width: 78, height: 50)
                    .background(KekosoTheme.windowBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : KekosoTheme.stroke,
                                          lineWidth: isSelected ? 2 : 1)
                    }
                Text(character.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? KekosoTheme.textPrimary : KekosoTheme.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(character.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
