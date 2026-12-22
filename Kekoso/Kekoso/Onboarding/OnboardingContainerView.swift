//
//  OnboardingContainerView.swift
//  Kekoso
//

import SwiftUI

/// Контейнер онбординга: прогресс через все пять шагов и подстановка текущего экрана.
///
/// Оформление — фиксированно тёмное, в стиле иконки, и от системной темы не зависит
/// (`KekosoTheme`). Онбординг — обложка продукта: он должен выглядеть одинаково у всех, иначе
/// половина людей увидит его в светлой теме, где градиент иконки читается совсем иначе.
///
/// Компоновка — одна узкая колонка: заголовок, содержимое, одна главная кнопка. Онбординг
/// это череда коротких решений, и каждый экран должен помещаться в один взгляд.
struct OnboardingContainerView: View {
    @StateObject private var flow: OnboardingFlow

    /// Что показать, когда онбординг пройден.
    let onFinished: () -> Void

    /// Хранилище моделей для шага загрузки. Инжектируется, чтобы превью не лезло в сеть.
    let modelStore: ModelStore?

    /// Единственный захват звука приложения — для шага проверки микрофона.
    let capture: AudioCapture?

    /// Запуск пробы хоткея. Подключается снаружи — сам контейнер о конвейере не знает.
    let runTrial: (@escaping (Result<String, ShortcutTrialFailure>) -> Void) -> Void

    @State private var isStepReady = true

    /// `flow` принимается опционально и достраивается внутри: значение по умолчанию у
    /// параметра Swift вычисляет вне изоляции вызывающего, а `OnboardingFlow` живёт на
    /// `MainActor`. Автозамыкание `StateObject` вычисляется уже на нём.
    init(
        flow: OnboardingFlow? = nil,
        modelStore: ModelStore? = nil,
        capture: AudioCapture? = nil,
        runTrial: @escaping (@escaping (Result<String, ShortcutTrialFailure>) -> Void) -> Void = { _ in },
        onFinished: @escaping () -> Void = {}
    ) {
        _flow = StateObject(wrappedValue: flow ?? OnboardingFlow())
        self.modelStore = modelStore
        self.capture = capture
        self.runTrial = runTrial
        self.onFinished = onFinished
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, KekosoTheme.titleBarInset)
                .padding(.bottom, 24)

            currentStep
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            footer
        }
        .frame(width: KekosoTheme.onboardingWindowWidth, height: KekosoTheme.onboardingWindowHeight)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
        .onChange(of: flow.stage) { _, stage in
            // Шаг с воротами стартует незакрытым; шаг без ворот — сразу открытым.
            isStepReady = !OnboardingGating.gatesContinue(stage)
        }
        .onChange(of: flow.isCompleted) { _, completed in
            if completed { onFinished() }
        }
    }

    /// Экран текущего шага.
    @ViewBuilder
    private var currentStep: some View {
        switch flow.stage {
        case .welcome:
            WelcomeStepView()
        case .permissions:
            PermissionsStepView(isReady: $isStepReady)
        case .microphone:
            if let capture {
                MicrophoneStepView(capture: capture)
            } else {
                OnboardingStepPlaceholderView(stage: .microphone)
            }
        case .model:
            ModelDownloadStepView(isReady: $isStepReady, store: modelStore)
        case .shortcut:
            ShortcutTrialStepView(isReady: $isStepReady, runTrial: runTrial)
        }
    }

    /// Шапка: стрелка «назад» и полоса прогресса в одну строку.
    ///
    /// Возврат живёт здесь, а не в подвале, потому что это навигация, а не решение. В подвале
    /// он спорил с главной кнопкой за внимание, будучи вторым по счёту действием на экране,
    /// где действие должно быть одно.
    ///
    /// Высота шапки сохраняется и там, где показывать в ней нечего: содержимое не должно
    /// уезжать под кнопки окна, а заголовки экранов — прыгать по вертикали между шагами.
    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                if OnboardingChrome.showsChrome(for: flow.stage) {
                    Button {
                        flow.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(GlassIconButtonStyle())
                    .accessibilityLabel("Back")
                }
            }
            .frame(width: 28, height: 28)

            if OnboardingChrome.showsChrome(for: flow.stage) {
                GradientProgressBar(value: flow.progress)
            } else {
                Spacer()
            }
        }
    }

    /// Подвал: одна главная кнопка во всю ширину.
    private var footer: some View {
        Button(OnboardingCopy.advanceTitle(for: flow.stage)) { flow.advance() }
            .buttonStyle(PrimaryActionButtonStyle(isEnabled: isStepReady))
            .keyboardShortcut(.defaultAction)
            .disabled(!isStepReady)
            .padding(.horizontal, 28)
            .padding(.bottom, 26)
            .padding(.top, 18)
    }
}

/// Обвязка шага — полоса прогресса и стрелка возврата.
nonisolated enum OnboardingChrome {
    /// Показывать ли обвязку на этом шаге.
    ///
    /// На первом экране нет ни полосы, ни стрелки: приветствие — это обложка, а не шаг.
    /// Полоса на нулевом прогрессе сообщала бы «ты уже в процессе» человеку, который ещё
    /// ничего не начал, а возвращаться ему всё равно некуда.
    ///
    /// Условие выведено из самого шага, а не перечислено списком: «первый» здесь означает
    /// ровно «предыдущего нет», и при добавлении шага в начало правило останется верным.
    static func showsChrome(for stage: OnboardingStage) -> Bool {
        stage.previous != nil
    }
}

/// Надписи, зависящие от места в онбординге.
nonisolated enum OnboardingCopy {
    /// Что написано на главной кнопке.
    ///
    /// На последнем шаге это не «Finish»: слово описывает завершение процедуры, а человек в
    /// этот момент не заканчивает настройку, а начинает пользоваться продуктом. Кнопка
    /// называется тем, что случится после нажатия.
    static func advanceTitle(for stage: OnboardingStage) -> String {
        stage.next == nil ? Localized.text("Start using Kekoso") : Localized.text("Continue")
    }
}

/// Заголовок шага: крупная строка и подпись под ней.
///
/// Один тип на все пять экранов, потому что типографика — то, что разъезжается первым: пять
/// экранов, набранных «примерно одинаково», выглядят как пять разных приложений. Подпись
/// принимается как `View`, а не как строка: в неё встраивается клавиша-значок (`KeycapView`),
/// и текстом это не выразить.
struct OnboardingStepHeader<Subtitle: View>: View {
    /// `LocalizedStringKey`, а не `String`: заголовок всегда приходит литералом с места
    /// вызова, и через ключ он переводится сам — `Text(String)` показал бы его как есть.
    let title: LocalizedStringKey
    @ViewBuilder let subtitle: () -> Subtitle

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(KekosoTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            subtitle()
                .font(.system(size: 13))
                .foregroundStyle(KekosoTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension OnboardingStepHeader where Subtitle == Text {
    /// Короткая форма, когда подпись — обычный текст.
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey) {
        self.init(title: title) { Text(subtitle) }
    }
}

extension View {
    /// Общие отступы содержимого шага. Одно место на все экраны: разъехавшиеся отступы
    /// заметны не поодиночке, а при переходе между шагами — как дёрганье заголовка.
    func onboardingStepPadding() -> some View {
        padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Какие шаги не пускают дальше, пока не выполнены.
///
/// Ворота стоят ровно там, где без выполнения шага продукт не работает: без разрешений
/// диктовка молча ничего не делает, без модели нечем распознавать, а без успешной пробы
/// человек уходит из онбординга с ощущением настроенного продукта и неработающей диктовкой.
/// Выбор микрофона воротами не является — у него есть рабочий дефолт.
nonisolated enum OnboardingGating {
    static func gatesContinue(_ stage: OnboardingStage) -> Bool {
        switch stage {
        case .permissions, .model, .shortcut:
            return true
        case .welcome, .microphone:
            return false
        }
    }
}

/// Заглушка одного шага. Настоящие экраны — задачи 24–29.
struct OnboardingStepPlaceholderView: View {
    let stage: OnboardingStage

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 34))
                .foregroundStyle(KekosoTheme.accent)
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String {
        switch stage {
        case .welcome:
            return Localized.text("Welcome to Kekoso")
        case .permissions:
            return Localized.text("Permissions")
        case .microphone:
            return Localized.text("Microphone")
        case .model:
            return Localized.text("Speech model")
        case .shortcut:
            return Localized.text("Your shortcut")
        }
    }

    private var symbol: String {
        switch stage {
        case .welcome:
            return "waveform"
        case .permissions:
            return "lock.shield"
        case .microphone:
            return "mic"
        case .model:
            return "arrow.down.circle"
        case .shortcut:
            return "command"
        }
    }
}

#Preview("Онбординг") {
    OnboardingContainerView()
        .preferredColorScheme(.dark)
}
