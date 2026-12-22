//
//  ShortcutTrialStepView.swift
//  Kekoso
//

import SwiftUI

/// Правила экрана пробы хоткея — момента «оно работает».
///
/// Этот экран последний, где неполадку ещё можно исправить, не выходя из онбординга, поэтому
/// каждая ошибка конвейера обязана превратиться здесь в понятный текст. Кнопка завершения
/// открывается **только** после успешного распознавания непустого текста: пропустить человека
/// дальше с неработающей диктовкой значит отдать ему сломанный продукт с ощущением, что
/// он всё настроил.
nonisolated enum ShortcutTrialStepLogic {
    /// Подсказка «что нажать» больше не ветвится по режиму: единственный жест, которому учит
    /// эта проба — Toggle Recording (R5, дефолт чистой установки), и сочетание для него
    /// читается прямо из `AppPreferences.shortcuts`, а не передаётся с предыдущего экрана —
    /// экраны делаются независимо, и назначение должно читаться, даже если до этого шага
    /// человек дошёл не по прямому пути онбординга.
    /// Начало подсказки — до значка клавиши.
    static var hintPrefix: String { Localized.text("Tap") }

    /// Конец подсказки — после значка клавиши. Между ними встаёт `KeycapView`: на этом экране
    /// человек первый раз ищет клавишу физически, и показать её значком важнее всего именно тут.
    static var hintSuffix: String { Localized.text("once, say something, then tap it again.") }

    /// Подсказка для пустого слота Toggle Recording. Слот необязательный (человек мог очистить
    /// его сам ещё до этого шага), и показывать здесь пустоту или `"?"` значило бы предлагать
    /// нажать то, чего нет — вместо этого экран называет вещи своими именами и отправляет
    /// туда, где назначение чинится.
    static var unassignedHint: String {
        Localized.text("""
            Toggle Recording isn’t assigned. Open Configuration → Keyboard Shortcuts to set it.
            """)
    }

    /// Можно ли завершать онбординг.
    static func canComplete(recognisedText: String?) -> Bool {
        guard let recognisedText else { return false }
        return !recognisedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Текст об ошибке пробы. `nil` — показывать нечего.
    ///
    /// Сообщения намеренно отличаются от боевых: там текст отправляет человека в History,
    /// здесь History ещё не существует в его картине мира, и отправлять туда — значит
    /// объяснять непонятное непонятным.
    static func errorText(for failure: ShortcutTrialFailure) -> String {
        switch failure {
        case .tooShort:
            return Localized.text("That was too short. Tap the shortcut, say something, then tap it again.")
        case .silence:
            return Localized.text("""
                Nothing was recognised. Check that the right microphone is selected and try again.
                """)
        case .microphoneUnavailable:
            return Localized.text("""
                Kekoso couldn’t open the microphone. Go back a step and check the permission.
                """)
        case .engineNotReady:
            return Localized.text("""
                The speech model isn’t ready yet. Go back a step and finish the download.
                """)
        }
    }
}

/// Что пошло не так на пробе хоткея.
enum ShortcutTrialFailure: Error, Equatable {
    /// Нажатие короче минимальной длительности реплики.
    case tooShort

    /// Распознавание вернуло пустоту.
    case silence

    /// Микрофон не открылся.
    case microphoneUnavailable

    /// Движок не готов — модель не докачана.
    case engineNotReady
}

/// Шаг онбординга «проба хоткея».
///
/// Распознанное попадает **в своё поле на этом экране**, а не через `TextDelivery` в чужое
/// приложение. Это проба распознавания, а не проба вставки: вставлять в неизвестно какое
/// окно посреди онбординга — значит поставить эксперимент на чужих данных.
struct ShortcutTrialStepView: View {
    /// Запуск пробы. Инжектируется: настоящий конвейер подключается контейнером онбординга,
    /// а превью и тесты обходятся без микрофона.
    let runTrial: (@escaping (Result<String, ShortcutTrialFailure>) -> Void) -> Void

    /// Готов ли шаг. Контейнер онбординга читает это, чтобы включить «Complete onboarding».
    @Binding var isReady: Bool

    @State private var recognisedText: String?
    @State private var failure: ShortcutTrialFailure?
    @State private var isRecording = false
    @State private var preferences = AppPreferences()

    init(
        isReady: Binding<Bool>,
        runTrial: @escaping (@escaping (Result<String, ShortcutTrialFailure>) -> Void) -> Void = { _ in }
    ) {
        _isReady = isReady
        self.runTrial = runTrial
    }

    private var canContinue: Bool {
        ShortcutTrialStepLogic.canComplete(recognisedText: recognisedText)
    }

    /// Назначение Toggle Recording. `nil`, если слот пуст — человек мог очистить его сам ещё
    /// до этого шага (см. `ShortcutTrialStepLogic.unassignedHint`).
    private var toggleTrigger: ShortcutTrigger? {
        preferences.shortcuts.bindings[.toggleRecording]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeader(title: "Try it once") {
                if let toggleTrigger {
                    HStack(spacing: 6) {
                        Text(ShortcutTrialStepLogic.hintPrefix)
                        KeycapView(trigger: toggleTrigger)
                        Text(ShortcutTrialStepLogic.hintSuffix)
                    }
                } else {
                    Text(ShortcutTrialStepLogic.unassignedHint)
                }
            }

            transcriptField

            if let failure {
                Label(ShortcutTrialStepLogic.errorText(for: failure), systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if canContinue {
                Label("Dictation works. You’re done.", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(KekosoTheme.success)
            }

            Spacer()
        }
        .onboardingStepPadding()
        .task { startListening() }
        .onChange(of: recognisedText) { _, _ in isReady = canContinue }
    }

    private var transcriptField: some View {
        ScrollView {
            Text(recognisedText ?? Localized.text("Your words will appear here."))
                .font(.system(size: 14))
                .foregroundStyle(recognisedText == nil ? KekosoTheme.textTertiary : KekosoTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .frame(height: 150)
        .kekosoBlock(highlighted: isRecording)
    }

    private func startListening() {
        runTrial { result in
            Task { @MainActor in
                isRecording = false
                switch result {
                case .success(let text):
                    recognisedText = text
                    failure = nil
                case .failure(let reason):
                    failure = reason
                }
            }
        }
    }
}

#Preview("Проба хоткея — успех") {
    ShortcutTrialStepView(isReady: .constant(true)) { completion in
        completion(.success("Проверка связи, один два три."))
    }
    .frame(width: KekosoTheme.onboardingWindowWidth, height: 460)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Проба хоткея — слишком коротко") {
    ShortcutTrialStepView(isReady: .constant(false)) { completion in
        completion(.failure(.tooShort))
    }
    .frame(width: KekosoTheme.onboardingWindowWidth, height: 460)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
