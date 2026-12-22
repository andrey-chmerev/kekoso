//
//  RecordingPanelView.swift
//  Kekoso
//

import SwiftUI

/// Содержимое плавающей панели записи: волна по уровню сигнала и подсказки.
///
/// Фон и скругления рисуются здесь, а не на слое `NSWindow`: `cornerRadius` на `NSWindow`
/// корректно не работает, поэтому окно полностью прозрачно, а всё видимое — это SwiftUI.
///
/// Композиция фазы `.recording` повторяет мокап с лендинга (`site/src/components/AppMock.astro`,
/// строки 85–120): точка записи с расходящимся кольцом, волна, подпись состояния и подсказка
/// клавиши — но с двумя осознанными отличиями от иллюстрации. Во-первых, волна здесь не
/// декоративная: она красится тем же `WaveformView`, что и в онбординге, и показывает
/// РЕАЛЬНЫЙ уровень сигнала, а не фейковую CSS-анимацию мокапа. Во-вторых, подсказка клавиши —
/// это реальное назначение Toggle Recording пользователя (`model.toggleTrigger`, перечитанное
/// из `AppPreferences` при каждом показе панели — см. `RecordingPanel.show()`, REV-3, R9), а не
/// текст «⌥ Space» с лендинга, который на этом экране никогда не был правдой (назначение может
/// быть любой из форм `ShortcutTrigger`, а не только комбинацией).
/// Подписи внутри панели намеренно остаются на системном `.secondary`, а не на
/// `KekosoTheme.textSecondary`. Панель — единственная поверхность приложения, которая висит
/// поверх ЧУЖИХ окон, и её подложка это материал: системный вторичный цвет над материалом
/// получает vibrancy и подстраивается под то, что просвечивает снизу, а фиксированный
/// «белый 62 %» — нет и на светлом чужом окне читается хуже. Здесь системный цвет решает
/// ту же задачу, ради которой в остальном приложении заведены токены.
struct RecordingPanelView: View {
    @ObservedObject var model: RecordingPanelModel

    /// Реагирует на системную настройку Accessibility → Display → «Reduce Transparency»
    /// (REV-2, AC11): подложка панели обязана стать непрозрачной, когда она включена.
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// Число столбиков компактной волны в панели и её ширина в точках — подогнаны под счёт
    /// мокапа (10 столбиков по 3 pt с зазором 3 pt), а не под полноширинные 21 из онбординга:
    /// в узкой панели волна делит строку с точкой записи, подписью и подсказкой клавиши.
    private static let compactWaveformBarCount = 10
    private static let compactWaveformBarWidth: CGFloat = 3
    private static let compactWaveformSpacing: CGFloat = 3
    private static let compactWaveformWidth: CGFloat =
        CGFloat(compactWaveformBarCount) * compactWaveformBarWidth
            + CGFloat(compactWaveformBarCount - 1) * compactWaveformSpacing

    var body: some View {
        Group {
            if RecordingWindowLogic.isPill(model.style) {
                pillContent
            } else {
                classicContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Подложка — полупрозрачная, а не непрозрачная заливка, как в мокапе: там панель
        // нарисована на собственном тёмном фоне композиции, а здесь она висит поверх ЧУЖОГО
        // окна произвольного цвета, и сквозь неё видно, куда именно вставится текст. На
        // macOS 26 это системное стекло (`glassEffect`), раньше — `.regularMaterial`.
        // Исключение — включённая Reduce Transparency (REV-2, AC11): тогда подложка обязана
        // стать непрозрачной, и `panelSurface` переключает её на `KekosoTheme.surface`.
        .modifier(PanelSurface(
            cornerRadius: cornerRadius,
            surface: RecordingPanelLogic.panelSurface(reduceTransparency: reduceTransparency),
            colorScheme: model.colorScheme
        ))
    }

    /// Скругление подложки. У пилюли оно равно половине высоты — то есть это капсула, а не
    /// маленький прямоугольник со скруглёнными углами: форма и есть то, чем `mini` отличается
    /// от классической панели с первого взгляда.
    private var cornerRadius: CGFloat {
        RecordingWindowLogic.isPill(model.style)
            ? RecordingWindowLogic.panelSize(for: model.style).height / 2
            : 18
    }

    /// Классический вид (R3): точка записи, волна и подсказка клавиши в один ряд, под ними —
    /// уведомление и кнопки.
    ///
    /// Слова «Listening» в строке больше нет. Оно дублировало то, что уже говорят красная
    /// точка и живая волна, а платой за дубль был перенос подсказки `Right ⌘` на вторую
    /// строку: на 280 pt ширины ряду не хватало места, и панель выглядела сломанной.
    private var classicContent: some View {
        VStack(spacing: model.dictationProfile == nil ? 10 : 5) {
            switch model.phase {
            case .connecting:
                ConnectingPhaseView(enteredAt: model.connectingEnteredAt ?? Date())
            case .recording:
                HStack(spacing: 12) {
                    RecordingDotView()
                    WaveformView(
                        levelProvider: model.levelProvider,
                        barCount: Self.compactWaveformBarCount,
                        barWidth: Self.compactWaveformBarWidth,
                        spacing: Self.compactWaveformSpacing,
                        minBarHeight: 4,
                        maxBarHeight: 22
                    )
                    .frame(width: Self.compactWaveformWidth, height: 26)
                    Spacer(minLength: 6)
                    if RecordingWindowLogic.showsKeycap(model.style), let toggleTrigger = model.toggleTrigger {
                        KeycapView(trigger: toggleTrigger)
                    }
                }
                if let profile = model.dictationProfile {
                    DictationProfileCaption(profile: profile)
                }
                // Ненавязчиво — подпись, а не алерт (REV-2): вторичный цвет, не
                // `KekosoTheme.warning`, и мелкий шрифт под волной.
                if let notice = model.notice, RecordingWindowLogic.showsText(model.style) {
                    Text(notice)
                        .font(.system(size: 10))
                        .lineLimit(4)
                        .help(notice)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if RecordingWindowLogic.showsHints(model.style) {
                    hints
                }
            case .processing:
                DictationStatusView(feedback: model.feedback, profile: model.dictationProfile)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, model.dictationProfile == nil ? 14 : 8)
    }

    /// Вид `Mini` (R4): пилюля, в которой нет ничего, кроме волны.
    ///
    /// Ни подписи состояния, ни подсказки клавиши, ни кнопок — человек, выбравший этот вид,
    /// просил минимум поверх чужого окна; останавливает он запись хоткеем, отменяет `esc`, а
    /// мышью — пунктом в меню-баре, который есть при любом виде окна.
    ///
    /// Пилюля живёт все три фазы, а не только запись: подключение к микрофону на Bluetooth
    /// занимает секунды, и молчащий экран в этот момент читался бы как «ничего не работает».
    /// Индикатор подключения появляется по тому же правилу задержки
    /// `RecordingPanelLogic.connectingRevealDelay`, что и в классике — иначе он мелькал бы на
    /// встроенном микрофоне при каждом нажатии хоткея.
    ///
    /// `promo` — та же пилюля с брендом слева (`RecordingWindowLogic.showsBrand`): иконка
    /// приложения и «kekoso.app», чтобы зритель ролика видел, чем надиктован текст. Бренд стоит
    /// во всех трёх фазах, а не только в записи, — иначе он мигал бы при каждом нажатии хоткея.
    private var pillContent: some View {
        HStack(spacing: 10) {
            if RecordingWindowLogic.showsBrand(model.style) {
                brand
            }
            Group {
                switch model.phase {
                case .connecting:
                    MiniConnectingView(enteredAt: model.connectingEnteredAt ?? Date())
                case .recording:
                    WaveformView(
                        levelProvider: model.levelProvider,
                        barCount: Self.compactWaveformBarCount,
                        barWidth: Self.compactWaveformBarWidth,
                        spacing: Self.compactWaveformSpacing,
                        minBarHeight: 3,
                        maxBarHeight: 20
                    )
                    .frame(width: Self.compactWaveformWidth, height: 24)
                case .processing:
                    ProgressView()
                        .controlSize(.small)
                }
            }
            // Волна занимает своё место во всех фазах — иначе бренд прыгал бы влево-вправо
            // при смене «подключаюсь → запись → распознаю».
            .frame(width: Self.compactWaveformWidth)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// Иконка приложения и адрес сайта. Иконка — та, что у приложения в Dock
    /// (`NSApp.applicationIconImage`), а не отдельный ассет: два логотипа однажды разъедутся.
    /// Адрес — `verbatim`: это имя, оно не переводится.
    private var brand: some View {
        HStack(spacing: 7) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
            Text(verbatim: "kekoso.app")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    /// `Stop` завершает запись и запускает распознавание, `Cancel` — отменяет её совсем;
    /// это разные действия, и обе кнопки остаются кликабельными явно.
    ///
    /// Подсказка рядом с `Cancel` рисует реальное назначение Cancel Recording
    /// (`model.cancelTrigger`) через `KeycapView` — тот же компонент, что рисует подсказку
    /// Toggle в мокап-строке выше, вместо прежнего жёсткого `esc`: Escape — лишь дефолт чистой
    /// установки (`ShortcutBindings.default`), а не гарантия, слот можно переназначить или
    /// очистить в настройках (R9). Пустое назначение — подсказки не рисуется вовсе, а не
    /// показывает пустой или «?»-значок. Саму кнопку `Cancel` решено не заменять голой подписью
    /// в стиле мокапа: мокап — иллюстрация одного статичного кадра, а здесь мышь обязана
    /// оставаться рабочим способом отмены наравне с клавишей (AC12) — прятать кликабельный путь
    /// ради визуального сходства с лендингом было бы регрессом доступности, и кнопка работает
    /// мышью независимо от того, назначено ли сочетание.
    private var hints: some View {
        HStack(spacing: 14) {
            Button("Stop") { model.onStop?() }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .semibold))

            Button {
                model.onCancel?()
            } label: {
                HStack(spacing: 5) {
                    Text("Cancel")
                    if let cancelTrigger = model.cancelTrigger {
                        KeycapView(trigger: cancelTrigger)
                    }
                }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }
}

/// Индикатор активной записи: точка `KekosoTheme.recordDot` с расходящимся и тающим кольцом
/// `KekosoTheme.recordPulse` — тот же приём, что `animate-ping` в мокапе лендинга
/// (`AppMock.astro`, строки 90–97).
///
/// Кольцо не анимируется при включённом Reduce Motion — остаётся только неподвижная точка.
/// Пульсация здесь чисто акцентная: фаза уже читается по самой точке и по живой волне,
/// поэтому убрать движение по системной настройке можно, не теряя ни одного бита информации —
/// ровно то, что требует доступность от необязательной анимации.
private struct RecordingDotView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    private static let dotDiameter: CGFloat = 10
    private static let pulseScale: CGFloat = 2.2

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(KekosoTheme.recordPulse)
                    .frame(width: Self.dotDiameter, height: Self.dotDiameter)
                    .scaleEffect(isPulsing ? Self.pulseScale : 1)
                    .opacity(isPulsing ? 0 : 0.7)
                    .animation(
                        .easeOut(duration: 1.1).repeatForever(autoreverses: false),
                        value: isPulsing
                    )
            }
            Circle()
                .fill(KekosoTheme.recordDot)
                .frame(width: Self.dotDiameter, height: Self.dotDiameter)
        }
        .frame(width: Self.dotDiameter * Self.pulseScale, height: Self.dotDiameter * Self.pulseScale)
        .onAppear { isPulsing = true }
    }
}

/// Содержимое фазы `.connecting`: индикатор и подпись появляются не раньше
/// `RecordingPanelLogic.connectingRevealDelay` после входа в фазу — иначе на встроенном
/// микрофоне, где подъём захвата укладывается в десятки миллисекунд, они мелькали бы при
/// каждом нажатии хоткея (AC16).
///
/// `TimelineView(.animation)`, а не таймер и `@State`: элапс — производная от текущего
/// времени кадра и момента входа, публиковать её незачем.
///
/// До истечения задержки — пустая распорка `Color.clear` без собственного фона: фон и так уже
/// красит вся панель одним `.regularMaterial` снаружи, второй слой здесь был бы лишним и на
/// глаз читался бы как мигание подложки в момент появления индикатора.
struct ConnectingPhaseView: View {
    let enteredAt: Date

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(enteredAt)
            if RecordingPanelLogic.shouldRevealConnecting(elapsed: elapsed) {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(height: 28)
                    Text("Connecting to your microphone…")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            } else {
                Color.clear
                    .frame(height: 28)
            }
        }
    }
}

/// Индикатор подключения в пилюле `Mini` — та же задержка, что у классической фазы
/// `.connecting`, но без подписи: в пилюле нет ни одного слова по определению вида (R4).
///
/// До истечения задержки — пустая распорка ровно той высоты, что занимает волна: иначе пилюля
/// схлопнулась бы в точку и тут же выросла, и это читалось бы как дёрганье окна.
struct MiniConnectingView: View {
    let enteredAt: Date

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(enteredAt)
            if RecordingPanelLogic.shouldRevealConnecting(elapsed: elapsed) {
                ProgressView()
                    .controlSize(.small)
            } else {
                Color.clear
                    .frame(height: 24)
            }
        }
    }
}

/// Волна уровня входного сигнала.
///
/// Перерисовывается через `TimelineView(.animation)`, а не через `@Published`: уровень
/// меняется десятки раз в секунду, и `@Published` гонял бы граф SwiftUI на каждый кадр.
/// Здесь же кадр берёт значение замыканием ровно в момент отрисовки, ничего не публикуя.
///
/// Геометрия столбиков параметризована (а не захардкожена), потому что у волны два разных
/// места обитания с разными пропорциями: во весь рост в онбординге (`MicrophoneStepView`,
/// дефолты — прежние 21 столбик по 4 pt) и узкой строкой в панели записи, где она делит место
/// с точкой, подписью и подсказкой клавиши (панель передаёт компактный счёт явно).
struct WaveformView: View {
    /// Количество столбиков волны по умолчанию — как было до появления панели, когда волна
    /// занимала всю ширину блока онбординга.
    static let barCount = 21

    let levelProvider: () -> Float

    var barCount: Int = Self.barCount
    var barWidth: CGFloat = 4
    var spacing: CGFloat = 4
    var minBarHeight: CGFloat = 4
    var maxBarHeight: CGFloat = 34

    var body: some View {
        TimelineView(.animation) { context in
            // Линейный пик → доля высоты по шкале в децибелах (`WaveformLogic`): иначе речь
            // обычной громкости едва шевелила волну, а полный размах требовал крика.
            let level = WaveformLogic.displayLevel(peak: levelProvider())
            let phase = context.date.timeIntervalSinceReferenceDate * 6

            HStack(alignment: .center, spacing: spacing) {
                ForEach(0..<barCount, id: \.self) { index in
                    Capsule()
                        .fill(KekosoTheme.accentVertical)
                        .frame(width: barWidth, height: barHeight(index: index, level: level, phase: phase))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Высота столбика: тихий сигнал даёт ровную линию, громкий — размах, спадающий к краям.
    private func barHeight(index: Int, level: CGFloat, phase: Double) -> CGFloat {
        let center = Double(barCount - 1) / 2
        let distanceFromCenter = center > 0 ? abs(Double(index) - center) / center : 0
        let envelope = CGFloat(cos(distanceFromCenter * .pi / 2))
        let oscillation = CGFloat(0.65 + 0.35 * sin(phase + Double(index) * 0.7))

        return minBarHeight + (maxBarHeight - minBarHeight) * level * envelope * oscillation
    }
}

#Preview("Connecting") {
    let model = RecordingPanelModel(levelProvider: { 0 })
    model.phase = .connecting
    return RecordingPanelView(model: model)
        .frame(width: RecordingPanel.panelSize.width, height: RecordingPanel.panelSize.height)
        .padding(40)
        .background(Color.black)
        .preferredColorScheme(.dark)
}

// Панель живёт поверх ЧУЖОГО окна, и оно не всегда тёмное (AC7): эта превьюшка держит панель
// над светлой подложкой — здесь проверяется, что `.regularMaterial` остаётся читаемым и над
// светлым чужим приложением, а не только над тёмным, как на лендинге.
#Preview("Recording — over a light window") {
    RecordingPanelView(model: RecordingPanelModel(levelProvider: { 0.6 }))
        .frame(width: RecordingPanel.panelSize.width, height: RecordingPanel.panelSize.height)
        .padding(40)
        .background(Color.white)
        .preferredColorScheme(.light)
}

#Preview("Recording — device substituted") {
    let model = RecordingPanelModel(levelProvider: { 0.4 })
    model.notice = "Your selected microphone isn’t available — recording on MacBook Pro Microphone instead."
    return RecordingPanelView(model: model)
        .frame(width: RecordingPanel.panelSize.width, height: RecordingPanel.panelSize.height)
        .padding(40)
        .background(Color.black)
        .preferredColorScheme(.dark)
}

#Preview("Processing") {
    let model = RecordingPanelModel(levelProvider: { 0 })
    model.phase = .processing
    return RecordingPanelView(model: model)
        .frame(width: RecordingPanel.panelSize.width, height: RecordingPanel.panelSize.height)
        .padding(40)
        .background(Color.black)
        .preferredColorScheme(.dark)
}

#Preview("Mini — запись") {
    let model = RecordingPanelModel(levelProvider: { 0.6 })
    model.style = .mini
    let size = RecordingWindowLogic.panelSize(for: .mini)
    return RecordingPanelView(model: model)
        .frame(width: size.width, height: size.height)
        .padding(40)
        .background(Color.black)
        .preferredColorScheme(.dark)
}

#Preview("Mini — распознавание") {
    let model = RecordingPanelModel(levelProvider: { 0 })
    model.style = .mini
    model.phase = .processing
    let size = RecordingWindowLogic.panelSize(for: .mini)
    return RecordingPanelView(model: model)
        .frame(width: size.width, height: size.height)
        .padding(40)
        .background(Color.white)
        .preferredColorScheme(.light)
}

#Preview("Promo — запись") {
    let model = RecordingPanelModel(levelProvider: { 0.6 })
    model.style = .promo
    model.phase = .recording
    let size = RecordingWindowLogic.panelSize(for: .promo)
    return RecordingPanelView(model: model)
        .frame(width: size.width, height: size.height)
        .padding(40)
        .background(Color.black)
        .preferredColorScheme(.dark)
}
