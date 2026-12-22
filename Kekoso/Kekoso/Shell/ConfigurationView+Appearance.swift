//
//  ConfigurationView+Appearance.swift
//  Kekoso
//

import SwiftUI

/// Раздел Appearance целиком: тема окна и вид окна записи.
///
/// Вынесен из `ConfigurationView` отдельным файлом — там уже шесть разделов, и добавление
/// седьмого перевалило файл за предел длины, который держит swiftlint. Дробление по разделам,
/// а не по случайной границе: раздел — это законченная тема, и читать его отдельно можно.
extension ConfigurationView {
    /// Раздел оформления: выбор темы окна из трёх вариантов.
    ///
    /// Плашки с миниатюрами, а не сегментированный контрол и не `radioGroup` соседнего
    /// раздела: так этот же выбор сделан в System Settings → Appearance. Слово «Dark» просит
    /// вспомнить, как выглядит тёмная тема, а картинка показывает это сразу — и заодно
    /// объясняет «Auto» без подписи, показывая обе половины.
    ///
    /// Строка собрана `LabeledContent`, а не голым `HStack`: по HIG настройка — это подпись
    /// слева и контрол справа, и раньше эту подпись бесплатно рисовал `Picker`. Убрав пикер
    /// ради миниатюр, подпись потеряли вместе с ним — здесь она возвращена явно.
    ///
    /// Текстовой подсказки про «Auto» нет намеренно: разрезанная пополам миниатюра говорит
    /// «одно из двух, по системе» без слов — ради этого плашки и заводились.
    ///
    /// Колбэка наверх здесь нет — в отличие от хоткея, которому нужно перенастроить живой
    /// `CGEventTap`. Записи в `AppPreferences` достаточно: `AdaptiveColorSchemeModifier`
    /// слушает `UserDefaults.didChangeNotification` и перекрашивает и окно, и панель записи
    /// сам.
    var appearanceSection: some View {
        Section("Appearance") {
            LabeledContent {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(AppearanceLogic.ordered, id: \.self) { setting in
                        AppearanceOptionView(setting: setting, isSelected: appearance == setting) {
                            appearance = setting
                        }
                    }
                }
            } label: {
                Text("Theme")
            }
            .onChange(of: appearance) { _, newSetting in
                preferences.appearance = newSetting
            }
            // Обратная сторона: значение могло измениться в обход пикера — другим процессом
            // (`defaults write`) или второй копией приложения. Окно к этому моменту уже
            // перекрасится (`AdaptiveColorSchemeModifier` слушает то же уведомление), и
            // пикер, застрявший на прежнем варианте, показывал бы не ту тему, что на экране.
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                appearance = preferences.appearance
            }

            recordingWindowRow
            recordingMascotRow
        }
    }

    private var recordingMascotRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Recording mascot", isOn: $callRecordingMascotEnabled)
            LabeledContent {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(RecordingMascotCharacter.allCases, id: \.self) { character in
                        RecordingMascotOptionView(
                            character: character, isSelected: recordingMascotCharacter == character
                        ) {
                            recordingMascotCharacter = character
                        }
                    }
                }
            } label: {
                Text("Recording character")
            }
            .disabled(!callRecordingMascotEnabled)
            HStack {
                Text("Your character walks on the left while the recording light pulses on the right.")
                    .font(.footnote)
                    .foregroundStyle(KekosoTheme.textSecondary)
                Spacer()
                Button("Preview", action: onPreviewRecordingMascot)
                    .help("Preview the selected character for 8 seconds without recording audio.")
            }
        }
        .onChange(of: callRecordingMascotEnabled) { _, enabled in
            preferences.callRecordingMascotEnabled = enabled
        }
        .onChange(of: recordingMascotCharacter) { _, character in
            preferences.callRecordingMascotCharacter = character
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            callRecordingMascotEnabled = preferences.callRecordingMascotEnabled
            recordingMascotCharacter = preferences.callRecordingMascotCharacter
        }
    }

    /// Вид окна записи (R2) — вторая строка того же раздела, что и тема.
    ///
    /// Здесь, а не отдельной секцией: обе настройки отвечают на один вопрос «как Kekoso
    /// выглядит», и разносить их по разным блокам значило бы заставить человека искать. Плашки
    /// с миниатюрами — по тому же доводу, что у темы: три слова требуют вообразить три
    /// незнакомых состояния, картинка показывает их сразу.
    ///
    /// Колбэка наверх нет и здесь: `RecordingPanel` перечитывает настройку при каждом показе
    /// панели, поэтому записи в `AppPreferences` достаточно — новый вид появится со следующей
    /// записи, без перезапуска приложения (AC16).
    private var recordingWindowRow: some View {
        LabeledContent {
            HStack(alignment: .top, spacing: 14) {
                ForEach(RecordingWindowLogic.ordered, id: \.self) { style in
                    RecordingWindowOptionView(style: style, isSelected: recordingWindow == style) {
                        recordingWindow = style
                    }
                }
            }
        } label: {
            Text("Recording window")
        }
        .onChange(of: recordingWindow) { _, newStyle in
            preferences.recordingWindow = newStyle
        }
        // Та же обратная сторона, что у темы: значение могло измениться в обход плашек —
        // другим процессом или второй копией приложения.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            recordingWindow = preferences.recordingWindow
        }
    }
}
