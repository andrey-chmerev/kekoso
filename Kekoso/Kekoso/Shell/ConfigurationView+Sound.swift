//
//  ConfigurationView+Sound.swift
//  Kekoso
//

import SwiftUI

/// Раздел `Sound Effects`: набор звуков границ записи и их громкость.
///
/// Вынесен отдельным файлом по тому же доводу, что `+Appearance.swift`, `+Shortcuts.swift`
/// и `+Application.swift`: пятая секция прямо в основном файле перевалила бы его за предел
/// длины, который держит swiftlint.
extension ConfigurationView {
    /// Секция настроек звука: сегментированный выбор набора и ползунок громкости.
    ///
    /// Оба элемента проигрывают звук старта сразу после изменения — так же, как System
    /// Settings проигрывают системный звук при выборе в списке. Услышать выбор, не начиная
    /// диктовку, человек иначе не может, а «Simple» и «Classic» на слух различаются сильнее,
    /// чем на бумаге.
    var soundSection: some View {
        Section("Sound Effects") {
            Picker(selection: $soundEffects) {
                ForEach(SoundEffectStyle.allCases, id: \.self) { style in
                    Text(style.title).tag(style)
                }
            } label: {
                Text("Sound effects")
            }
            .pickerStyle(.segmented)
            .onChange(of: soundEffects) { _, newValue in
                preferences.soundEffects = newValue
                sounds?.play(.start)
            }

            LabeledContent("Volume") {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.fill")
                    Slider(value: $soundEffectVolume, in: 0...1) { isEditing in
                        // Звук — по отпусканию ползунка, а не на каждое его микродвижение:
                        // иначе перетаскивание превратилось бы в очередь щелчков, налезающих
                        // друг на друга.
                        guard !isEditing else { return }
                        preferences.soundEffectVolume = soundEffectVolume
                        sounds?.play(.start)
                    }
                    .frame(maxWidth: 220)
                    Image(systemName: "speaker.wave.3.fill")
                }
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
            }
            // Выключенный звук нечем делать громче — ползунок остаётся видимым, но неактивным:
            // спрятать его значило бы дёргать высоту секции при каждом переключении набора.
            .disabled(soundEffects == .off)
        }
    }
}
