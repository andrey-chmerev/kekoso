//
//  ModelDownloadStepView.swift
//  Kekoso
//

import SwiftUI

/// Что показывает экран загрузки модели.
nonisolated enum ModelDownloadState: Equatable {
    /// Загрузка ещё не начиналась.
    case idle

    /// Идёт загрузка: текущая фаза и доля выполнения.
    ///
    /// В состоянии лежит сама фаза, а не готовая подпись: экраны показывают её по-разному —
    /// онбординг молчит про счётчик файлов, библиотека моделей его показывает, — и решать
    /// это должен экран, а не общее состояние.
    case running(phase: DownloadPhase, fraction: Double)

    /// Загрузка сорвалась. `canRetry` различает «повторить» и «повтор не поможет».
    case failed(message: String, canRetry: Bool)

    /// Модель установлена и прошла проверку целостности.
    case ready
}

/// Правила экрана загрузки модели.
///
/// Два места, где легко сделать «висящий прогресс-бар» вместо интерфейса:
///
/// 1. **Фаза `compiling`.** После последнего скачанного байта модель ещё не готова, и это
///    занимает заметное время. Без отдельной подписи пользователь видит 100% и решает, что
///    приложение зависло — то есть закрывает его посреди операции.
/// 2. **Блокировка сети против обрыва.** Обрыв чинится повтором, блокировка корпоративным
///    прокси — нет, и предлагать в этом случае «Retry» значит гонять человека по кругу.
///    `ModelStore` эти ошибки уже различает; экран обязан довести различие до текста.
nonisolated enum ModelDownloadStepLogic {
    /// Подпись под кольцом на экране онбординга. `nil` — подписывать нечего.
    ///
    /// Пока идёт скачивание, подписи нет: кольцо само показывает, что происходит, а счётчик
    /// файлов и проценты — это цифры, за которыми человек всё равно не следит.
    ///
    /// А вот на финальной фазе подпись обязательна, и это не вкусовщина. Байты уже кончились,
    /// кольцо замкнулось, но работа продолжается ещё заметное время: модель готовится к
    /// Neural Engine. Без единственной строки человек видит полное кольцо, решает, что
    /// приложение зависло, и закрывает его посреди операции.
    static func caption(for phase: DownloadPhase) -> String? {
        switch phase {
        case .listing, .downloading:
            return nil
        case .compiling:
            return phaseText(.compiling)
        }
    }

    /// Подпись текущей фазы. Полная, со счётчиком файлов — для библиотеки моделей.
    static func phaseText(_ phase: DownloadPhase) -> String {
        switch phase {
        case .listing:
            return Localized.text("Looking up the model files…")
        case .downloading(let completed, let total):
            return Localized.text("Downloading — file \(completed) of \(total)")
        case .compiling:
            return Localized.text("Preparing the model for the Neural Engine…")
        }
    }

    /// Текст и доступность повтора для ошибки загрузки.
    static func failure(for error: ModelStoreError) -> ModelDownloadFailure {
        switch error {
        case .interrupted:
            return ModelDownloadFailure(
                message: Localized.text("""
                    The download was interrupted. Retrying picks up where it stopped — \
                    you won’t start over.
                    """),
                canRetry: true
            )
        case .networkBlocked:
            return ModelDownloadFailure(
                message: Localized.text("""
                    Kekoso can’t reach the model host. This usually means a network filter or \
                    company proxy is blocking it. Retrying won’t help until that changes — \
                    you can also install the model manually.
                    """),
                canRetry: false
            )
        case .insufficientDiskSpace(let required, let available):
            return ModelDownloadFailure(
                message: Localized.text("""
                    The model needs \(byteText(required)), but only \(byteText(available)) is free. \
                    Free up some space and try again.
                    """),
                canRetry: true
            )
        case .checksumMismatch, .sizeMismatch:
            return ModelDownloadFailure(
                message: Localized.text("""
                    The downloaded model didn’t match its checksum, so Kekoso removed it. \
                    A broken model is worse than none. Try downloading again.
                    """),
                canRetry: true
            )
        case .unexpectedStatusCode(let code, _):
            return ModelDownloadFailure(
                message: Localized.text("""
                    The model host answered with an unexpected error (\(code)). Try again in a moment.
                    """),
                canRetry: true
            )
        case .fileMissing, .manifestMissing:
            return ModelDownloadFailure(
                message: Localized.text("The installed model is incomplete. Downloading it again will repair it."),
                canRetry: true
            )
        case .cancelled:
            return ModelDownloadFailure(message: Localized.text("The download was cancelled."), canRetry: true)
        }
    }

    /// Можно ли идти дальше. Только после успешной проверки целостности: модель, скачанная
    /// наполовину, проявит себя не здесь, а на первой диктовке.
    static func canContinue(_ state: ModelDownloadState) -> Bool {
        state == .ready
    }

    /// Известна ли доля выполнения.
    ///
    /// Ноль означает не «ничего не скачано», а «считать ещё нечего»: на фазе перечисления
    /// файлов общий размер неизвестен. Кольцо в этот момент крутится, а не стоит на нуле —
    /// неподвижное кольцо человек читает как зависание.
    static func isFractionKnown(_ fraction: Double) -> Bool {
        fraction > 0
    }

    /// Человекочитаемый размер на языке интерфейса.
    ///
    /// Локаль задаётся явно, а не берётся системная: у форматтера по умолчанию `Locale
    /// .current`, то есть язык **системы**, — и человек, выбравший в настройках английский
    /// на русской системе, увидел бы «483 МБ» посреди английского текста.
    static func byteText(_ bytes: Int64) -> String {
        bytes.formatted(
            .byteCount(style: .file, allowedUnits: [.mb, .gb])
            .locale(Localized.locale)
        )
    }
}

/// Текст ошибки загрузки и то, имеет ли смысл предлагать повтор.
struct ModelDownloadFailure: Equatable {
    let message: String
    let canRetry: Bool
}

extension View {
    /// Подпись под кольцом.
    ///
    /// Оверлеем со сдвигом, а не строкой в стопке: подпись появляется только на финальной
    /// фазе, и если бы она занимала место в потоке, кольцо в этот момент подпрыгивало бы
    /// вверх. Кольцо должно стоять неподвижно ровно по центру — этого и просили.
    func caption(_ text: String?, tone: Color) -> some View {
        overlay(alignment: .bottom) {
            if let text {
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(tone)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 300)
                    .offset(y: 46)
            }
        }
    }
}

/// Кольцо загрузки со знаком поставщика модели внутри.
///
/// Кольцо, а не полоса: загрузка модели — самый долгий шаг онбординга, единственный, где
/// человек сидит и ждёт, и на нём ожидание должно быть центром экрана, а не строчкой в углу.
///
/// Кольцо крутится, пока считать нечего (фаза перечисления файлов), и заполняется, когда доля
/// известна. Разница существенная: неподвижное кольцо на нуле человек читает как «зависло».
struct ModelDownloadRing: View {
    /// Доля выполнения, `0...1`. Ноль означает «доля ещё неизвестна».
    let fraction: Double

    /// Модель уже установлена — кольцо замкнуто.
    let isComplete: Bool

    /// Имя картинки знака поставщика в каталоге ресурсов.
    ///
    /// Сейчас там лежит логотип NVIDIA — владелец продукта положил его сознательно. Стоит
    /// помнить, на каком основании: лицензия модели (CC-BY-4.0) обязывает указать авторство,
    /// но прав на товарный знак не даёт, и его использование регулируется правилами NVIDIA
    /// отдельно. Если правила изменятся или знак понадобится убрать, достаточно удалить
    /// картинку из `Assets.xcassets`: код сам вернётся к текстовой подписи, и ни один экран
    /// не сломается.
    static let vendorLogoAssetName = "ModelVendorLogo"

    private static let diameter: CGFloat = 136
    private static let lineWidth: CGFloat = 8

    @State private var spins = false

    private var isDeterminate: Bool {
        ModelDownloadStepLogic.isFractionKnown(fraction)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.09), lineWidth: Self.lineWidth)

            arc

            vendorMark
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .onAppear { spins = true }
    }

    @ViewBuilder
    private var arc: some View {
        let stroke = StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round)

        if isComplete {
            Circle()
                .stroke(KekosoTheme.accentSweep, style: stroke)
        } else if isDeterminate {
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(KekosoTheme.accentSweep, style: stroke)
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: fraction)
        } else {
            Circle()
                .trim(from: 0, to: 0.2)
                .stroke(KekosoTheme.accentSweep, style: stroke)
                .rotationEffect(.degrees(spins ? 360 : 0))
                .animation(.linear(duration: 1.1).repeatForever(autoreverses: false), value: spins)
        }
    }

    /// Знак поставщика модели: картинка, если она положена в ресурсы, иначе — имя словами.
    @ViewBuilder
    private var vendorMark: some View {
        if let logo = NSImage(named: Self.vendorLogoAssetName) {
            Image(nsImage: logo)
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 56)
        } else {
            VStack(spacing: 2) {
                Text("NVIDIA")
                    .font(.system(size: 15, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(KekosoTheme.textPrimary)
                Text("Parakeet")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(KekosoTheme.textSecondary)
            }
        }
    }
}

/// Шаг онбординга «модель»: загрузка Parakeet TDT v3 int8 с прогрессом по фазам.
struct ModelDownloadStepView: View {
    /// Хранилище моделей. Инжектируется, чтобы превью не лезло в сеть.
    let store: ModelStore?

    /// Готов ли шаг. Контейнер онбординга читает это, чтобы включить «Continue».
    @Binding var isReady: Bool

    @State private var state: ModelDownloadState = .idle

    private let descriptor = ModelDescriptor.parakeetTDTv3Int8

    init(isReady: Binding<Bool>, store: ModelStore? = nil) {
        _isReady = isReady
        self.store = store
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeader(title: "Download the speech model") {
                Text(Localized.text("""
                    \(descriptor.displayName) runs entirely on this Mac and becomes your default model. \
                    It’s about \(ModelDownloadStepLogic.byteText(descriptor.approximateTotalSizeBytes)).
                    """))
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Без распорки снизу: кольцо само занимает всё оставшееся место и встаёт по его
            // центру, поэтому отступ до заголовка сверху и до кнопки снизу одинаковый.
            // Распорка забрала бы половину этого места себе и сдвинула кольцо вверх.
            content
        }
        .onboardingStepPadding()
        .task { await startIfNeeded() }
        .onChange(of: state) { _, newState in
            isReady = ModelDownloadStepLogic.canContinue(newState)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .idle:
            Button("Download") { Task { await download() } }
                .buttonStyle(GhostButtonStyle(emphasis: .prominent))

        case .running(let phase, let fraction):
            centred {
                ModelDownloadRing(fraction: fraction, isComplete: false)
                    .caption(ModelDownloadStepLogic.caption(for: phase), tone: KekosoTheme.textSecondary)
            }

        case .failed(let message, let canRetry):
            VStack(alignment: .leading, spacing: 12) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                if canRetry {
                    Button("Retry") { Task { await download() } }
                        .buttonStyle(GhostButtonStyle(emphasis: .prominent))
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .kekosoBlock()

        case .ready:
            centred {
                ModelDownloadRing(fraction: 1, isComplete: true)
                    .caption(Localized.text("The model is installed and verified."), tone: KekosoTheme.success)
            }
        }
    }

    /// Ставит содержимое ровно по центру свободного места — так, чтобы отступ до заголовка
    /// сверху и до кнопки снизу был одинаковым.
    @ViewBuilder
    private func centred(@ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startIfNeeded() async {
        guard case .idle = state, let store else { return }
        if (try? store.verify(descriptor)) != nil {
            state = .ready
            return
        }
        await download()
    }

    private func download() async {
        guard let store else { return }
        state = .running(phase: .listing, fraction: 0)

        do {
            try await store.download(descriptor) { progress in
                Task { @MainActor in
                    state = .running(phase: progress.phase, fraction: progress.fractionCompleted)
                }
            }
            try store.verify(descriptor)
            state = .ready
        } catch let error as ModelStoreError {
            let failure = ModelDownloadStepLogic.failure(for: error)
            state = .failed(message: failure.message, canRetry: failure.canRetry)
        } catch {
            let failure = ModelDownloadStepLogic.failure(for: DownloadErrorClassifier.classify(error))
            state = .failed(message: failure.message, canRetry: failure.canRetry)
        }
    }
}

#Preview("Загрузка модели") {
    ModelDownloadStepView(isReady: .constant(false))
        .frame(width: KekosoTheme.onboardingWindowWidth, height: 460)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
