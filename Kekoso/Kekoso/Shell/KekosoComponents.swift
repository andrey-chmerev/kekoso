//
//  KekosoComponents.swift
//  Kekoso
//

/// Компоненты, собранные из токенов `KekosoTheme`: индикатор прогресса, стили кнопок и
/// модификаторы блока и бейджа. Отделены от самой палитры, потому что палитра — это
/// значения, а здесь — их применение; вместе файл перевалил за лимит длины.

import AppKit
import SwiftUI

/// Градиентный индикатор прогресса онбординга.
///
/// Собственный, а не `ProgressView(.linear)`: системный красится акцентом системы, и градиент
/// иконки в него не поставить. А прогресс — самый заметный элемент экрана после заголовка.
///
/// По залитой части непрерывно проходит блик слева направо. Он не показывает никакого
/// состояния и нужен ровно за одним: пока человек читает экран, полоса остаётся живой, а не
/// выглядит нарисованной. Блик слабый намеренно — заметный отвлекал бы от текста, ради
/// которого экран и открыт.
struct GradientProgressBar: View {
    /// Доля пройденного, `0...1`.
    let value: Double

    /// Ширина блика и время его прохода.
    private static let shimmerWidth: CGFloat = 70
    private static let shimmerDuration: Double = 2.1

    @State private var shimmerPhase: CGFloat = 0

    private var fraction: CGFloat {
        max(0, min(1, CGFloat(value)))
    }

    var body: some View {
        GeometryReader { geometry in
            let filledWidth = fraction * geometry.size.width

            ZStack(alignment: .leading) {
                // Незалитая дорожка. Раньше был белый литерал — поверхность была всегда
                // тёмной, теперь тема переключаемая, и нужен токен.
                Capsule(style: .continuous)
                    .fill(KekosoTheme.stroke)

                Capsule(style: .continuous)
                    .fill(KekosoTheme.accent)
                    .overlay {
                        shimmer(travelling: filledWidth)
                    }
                    .clipShape(Capsule(style: .continuous))
                    .frame(width: filledWidth)
                    .animation(.easeOut(duration: 0.25), value: fraction)
            }
        }
        .frame(height: 4)
        .onAppear {
            withAnimation(.linear(duration: Self.shimmerDuration).repeatForever(autoreverses: false)) {
                shimmerPhase = 1
            }
        }
    }

    /// Блик, идущий по залитой части. Стартует за левым краем и уходит за правый, поэтому
    /// появление и исчезновение не видно — виден только проход.
    private func shimmer(travelling filledWidth: CGFloat) -> some View {
        let travel = filledWidth + Self.shimmerWidth * 2
        return LinearGradient(
            colors: [.clear, KekosoTheme.onAccent.opacity(0.55), .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: Self.shimmerWidth)
        .offset(x: -Self.shimmerWidth + shimmerPhase * travel)
        .frame(maxWidth: .infinity, alignment: .leading)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}

/// Главная кнопка шага: широкая, залитая градиентом иконки.
struct PrimaryActionButtonStyle: ButtonStyle {
    /// Доступна ли кнопка. Своё поле, а не `\.isEnabled`: у залитой градиентом кнопки
    /// системное затемнение выключенного состояния не работает, гасить приходится вручную.
    let isEnabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isEnabled ? KekosoTheme.onAccent : KekosoTheme.textTertiary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(KekosoTheme.accent)
                    .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.18)
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

/// Второстепенная кнопка: без заливки, только текст. Для «Back» и «Allow».
struct GhostButtonStyle: ButtonStyle {
    /// Насколько кнопка заметна. `prominent` — действие, которого от человека ждут на этом
    /// шаге (выдать разрешение), `quiet` — навигация.
    enum Emphasis {
        case prominent
        case quiet
    }

    var emphasis: Emphasis = .quiet

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(emphasis == .prominent ? KekosoTheme.blue : KekosoTheme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background {
                // Раньше здесь был белый литерал — поверхность была всегда тёмной. Тема
                // стала переключаемой, и первый заход на `raised` кнопку почти погасил:
                // ghost-кнопка обычно лежит на фоне окна, а не на карточке, и в светлой теме
                // разница между этими слоями — 1.03:1. `controlFill` подкрашивает фон
                // (белым в тёмной теме, чёрным в светлой), поэтому обе темы получают
                // одинаковую по силе разницу между обычным и нажатым состоянием.
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(KekosoTheme.controlFill.opacity(configuration.isPressed ? 1 : 0.5))
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Круглая кнопка-значок онбординга («назад» в левом верхнем углу), где вид проверен и менять
/// его незачем. Действия строки очереди собраны иначе — `GlassIconActionButton` ниже: там
/// нужна ещё и подсветка значка под курсором, а `ButtonStyle` состояния держать не умеет.
struct GlassIconButtonStyle: ButtonStyle {
    /// Диаметр кружка. 28 pt — размер кнопки «назад»; в строке очереди действия мельче (24 pt),
    /// но не ниже минимальных для macOS 20×20 pt.
    var diameter: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(KekosoTheme.textPrimary)
            .frame(width: diameter, height: diameter)

        return Group {
            if #available(macOS 26.0, *) {
                label.glassEffect(.regular.interactive(), in: Circle())
            } else {
                label
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay {
                        Circle().strokeBorder(KekosoTheme.stroke, lineWidth: 1)
                    }
            }
        }
        .opacity(configuration.isPressed ? 0.7 : 1)
        .contentShape(Circle())
    }
}

/// Стеклянные кнопки раздела — на **родном** стиле macOS 26 `.buttonStyle(.glass)`, а не на
/// своей имитации.
///
/// Своя версия стекла уже была написана и выброшена: подсветку под курсором, отклик на нажатие
/// и форму система умеет сама, и любая ручная имитация этих состояний отличается от соседнего
/// системного контрола — что и было видно глазом. Здесь остаётся только выбор ветки по версии
/// (цель сборки — macOS 14.0, `.glass` появился в 26.0) и фолбэк на `GhostButtonStyle`, чтобы
/// на 14–15 раздел не выпадал из общего языка приложения.
extension View {
    /// Кнопка-капсула действия: «Choose Files…», «Add», «Clear finished».
    ///
    /// Кнопка-капсула действия: «Choose Files…», «Add», «Clear finished».
    ///
    /// Тот же механизм, что у иконочных кружков (`glassIconSurface`), а не системный
    /// `buttonStyle(.glass)`: тот приносит стекло, но его подсветка под курсором на нашем
    /// тёмном фоне неразличима, и капсулы выглядели мёртвыми рядом с ожившими кружками.
    /// `GlassCapsuleButtonStyle` добавляет к системному стеклу ровно то же, что даёт отклик
    /// кружкам, — смену цвета подписи под указателем.
    ///
    /// У `prominent` синяя только подпись, подложка — обычное стекло. `tint` для этого не
    /// годится: он красит саму стеклянную подложку, и кнопка выбора файлов заливалась голубым
    /// целиком — заметность вместо акцента превращалась в пятно.
    func glassButton(emphasis: GhostButtonStyle.Emphasis = .quiet) -> some View {
        buttonStyle(GlassCapsuleButtonStyle(emphasis: emphasis))
    }

    /// Круглая иконочная кнопка — действия строки очереди.
    ///
    /// Стекло рисуется `glassEffect(.regular.interactive())`, а не `buttonStyle(.glass)`, и это
    /// осознанно: рядом в строке стоит меню выгрузки, а `Menu` даже со `menuStyle(.button)`
    /// рисует себя по-своему — кнопка и меню выходили разной формы и с разным стеклом. Один
    /// механизм на оба даёт гарантированно одинаковый кружок, а реакцию на указатель и нажатие
    /// `interactive()` приносит ту же, что и родной стиль кнопки (документация Apple,
    /// «Applying Liquid Glass to custom views»).
    @ViewBuilder
    func glassIconSurface() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Circle())
        } else {
            background(.ultraThinMaterial, in: Circle())
                .overlay { Circle().strokeBorder(KekosoTheme.stroke, lineWidth: 1) }
        }
    }
}

/// Стеклянная капсула действия. Стекло — системное (`glassEffect(.regular.interactive())`),
/// отклик подписи — свой: `@State` для наведения нельзя завести ни в функции расширения, ни в
/// самом `ButtonStyle`, поэтому тело вынесено во вложенный `View`.
struct GlassCapsuleButtonStyle: ButtonStyle {
    var emphasis: GhostButtonStyle.Emphasis = .quiet

    func makeBody(configuration: Configuration) -> some View {
        GlassCapsuleButtonBody(configuration: configuration, emphasis: emphasis)
    }
}

private struct GlassCapsuleButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    let configuration: ButtonStyle.Configuration
    let emphasis: GhostButtonStyle.Emphasis

    var body: some View {
        surface
            .opacity(stateOpacity)
            .contentShape(Capsule(style: .continuous))
            // Выключенная кнопка под курсором не загорается: подсветка обещала бы нажатие,
            // которого не будет.
            .onHover { isHovered = isEnabled && $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    @ViewBuilder
    private var surface: some View {
        let label = configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(titleColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)

        if #available(macOS 26.0, *) {
            label.glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
        } else {
            // На 14–15 стекла нет вовсе, поэтому отклик под курсором рисуется заливкой —
            // единственным, что там доступно.
            label.background {
                Capsule(style: .continuous)
                    .fill(KekosoTheme.controlFill.opacity(isHovered ? 1 : 0.5))
            }
        }
    }

    /// Под курсором подпись становится заметнее — это и есть отклик, который человек ждёт до
    /// нажатия. У `prominent` синий остаётся синим, только светлее: смена цвета на другой
    /// сбивала бы с толку.
    private var titleColor: Color {
        switch emphasis {
        case .prominent: return isHovered ? KekosoTheme.periwinkle : KekosoTheme.blue
        case .quiet: return isHovered ? KekosoTheme.textPrimary : KekosoTheme.textSecondary
        }
    }

    private var stateOpacity: Double {
        guard isEnabled else { return 0.4 }
        return configuration.isPressed ? 0.75 : 1
    }
}

/// Значок иконочной кнопки: один размер, вес и поля на все такие кнопки.
///
/// Поля заданы здесь, а не отданы `controlSize`: у стеклянного стиля они мелкие, и значок
/// упирался в край кружка. Видимый кружок выходит `side + 2 × padding`, то есть 34 pt при
/// символе 13 pt — значку есть чем дышать, а соседние действия строки одного калибра.
struct GlassIconLabel: View {
    private static let symbolSize: CGFloat = 13
    private static let side: CGFloat = 18
    private static let padding: CGFloat = 8

    let systemImage: String
    let color: Color

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: Self.symbolSize, weight: .medium))
            .foregroundStyle(color)
            .frame(width: Self.side, height: Self.side)
            .padding(Self.padding)
            .contentShape(Circle())
    }
}

/// Иконочная кнопка строки очереди — удаление и всё, что к нему по форме приравнено.
///
/// Отдельный тип, а не модификатор: подсветка значка под курсором требует `@State`, а его
/// нельзя завести ни в функции расширения, ни в `ButtonStyle`. Само стекло и его отклик на
/// наведение и нажатие остаются за системой — здесь только цвет значка.
///
/// `hoverTint` у удаления — `danger`: строка уходит из списка, и красный значок предупреждает
/// об этом до нажатия. Цвет не единственный признак: у кнопки есть и тултип, и
/// accessibility-подпись, а сам символ `trash` говорит о действии сам.
struct GlassIconActionButton: View {
    let systemImage: String
    var hoverTint: Color?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            GlassIconLabel(
                systemImage: systemImage,
                color: isHovered ? (hoverTint ?? KekosoTheme.textPrimary) : KekosoTheme.textSecondary
            )
            .glassIconSurface()
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// Заливка и обводка `kekosoBlock()`. Отдельный `ViewModifier`, а не тело прямо в
/// `extension View`: `@Environment` внутри функции расширения не читается вовсе — свойство
/// с `@Environment` обязано жить в структуре, которую SwiftUI умеет инжектировать
/// (`View`/`ViewModifier`/`App`/`Scene`), поэтому чтение настройки Reduce Transparency
/// вынесено сюда.
private struct KekosoBlockModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let highlighted: Bool

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: KekosoTheme.blockCornerRadius, style: .continuous)
                    .fill(KekosoTheme.blockFill(reduceTransparency: reduceTransparency, highlighted: highlighted))
            }
            .overlay {
                RoundedRectangle(cornerRadius: KekosoTheme.blockCornerRadius, style: .continuous)
                    .strokeBorder(
                        highlighted ? AnyShapeStyle(KekosoTheme.accent) : AnyShapeStyle(KekosoTheme.stroke),
                        lineWidth: highlighted ? 1.5 : 1
                    )
            }
    }
}

/// Заливка `kekosoBadge()` — тот же приём, что и у `KekosoBlockModifier`, ровно по той же
/// причине: `@Environment` читается модификатором, не функцией расширения.
private struct KekosoBadgeModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let tone: KekosoTheme.BadgeTone

    func body(content: Content) -> some View {
        content
            .font(.system(size: KekosoBadgeMetrics.fontSize, weight: KekosoBadgeMetrics.fontWeight))
            .foregroundStyle(KekosoTheme.badgeForeground(tone: tone) ?? KekosoTheme.textPrimary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                KekosoTheme.badgeFill(reduceTransparency: reduceTransparency, tone: tone),
                in: Capsule()
            )
    }
}

/// Размеры бейджа — в одном месте, потому что их читает не только сам бейдж: выравнивание
/// точки в `KekosoActiveBadge` считается от кегля и начертания его текста.
enum KekosoBadgeMetrics {
    static let fontSize: CGFloat = 9
    static let fontWeight: Font.Weight = .semibold

    /// Диаметр точки состояния.
    static let dotDiameter: CGFloat = 5

    /// На сколько центр точки стоит выше базовой линии текста, чтобы они читались на одной
    /// высоте.
    ///
    /// Половина **строчной** высоты (x-height), а не половина строки и не половина прописных.
    /// Слово в бейдже набрано в нижнем регистре, и глаз видит его середину там, где середина
    /// у «a», «c», «e», — а не там, где середина у прописной «A». Центр строки, который берёт
    /// `VerticalAlignment.center` по умолчанию, стоит ещё выше: в строку заложены выносные
    /// вверх и вниз, которых в слове может не быть вовсе. Отсюда и бралось то, что видно
    /// глазом: точка висит выше слова.
    ///
    /// Считается от системного шрифта того же кегля и начертания, а не подбирается числом, —
    /// иначе смена кегля бейджа тихо ломает выравнивание.
    static var dotCenterAboveBaseline: CGFloat {
        NSFont.systemFont(ofSize: fontSize, weight: fontWeight.appKit).xHeight / 2
    }
}

/// Мост между весом SwiftUI и весом AppKit: метрики шрифта (`xHeight`) живут в `NSFont`, а
/// сам бейдж задаёт начертание в терминах `Font.Weight`. Заводится ровно для тех значений,
/// которые бейдж использует, — гадать за остальные незачем.
private extension Font.Weight {
    var appKit: NSFont.Weight {
        switch self {
        case .semibold: return .semibold
        case .bold: return .bold
        case .medium: return .medium
        default: return .regular
        }
    }
}

/// Выравнивание по оптическому центру слова: точка состояния и текст бейджа.
private extension VerticalAlignment {
    enum BadgeDotCenter: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    static let badgeDotCenter = VerticalAlignment(BadgeDotCenter.self)
}

/// Бейдж работающего состояния: точка и слово рядом, на одной оптической высоте.
///
/// Отдельным типом, а не парой вью в вызывающем месте: выравнивание точки — деталь, которую
/// каждому следующему бейджу пришлось бы повторять, а повторяют такое обычно неточно.
struct KekosoActiveBadge: View {
    /// `LocalizedStringKey` — слово бейджа приходит литералом («active») и переводится по ключу.
    let title: LocalizedStringKey

    var body: some View {
        HStack(alignment: .badgeDotCenter, spacing: 3) {
            Circle()
                .fill(KekosoTheme.success)
                .frame(width: KekosoBadgeMetrics.dotDiameter, height: KekosoBadgeMetrics.dotDiameter)
                .alignmentGuide(.badgeDotCenter) { $0[VerticalAlignment.center] }
            Text(title)
                .alignmentGuide(.badgeDotCenter) { dimensions in
                    dimensions[.firstTextBaseline] - KekosoBadgeMetrics.dotCenterAboveBaseline
                }
        }
        .kekosoBadge(tone: .active)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Блок внутри карточки: приподнятый фон и тонкая обводка.
    func kekosoBlock(highlighted: Bool = false) -> some View {
        modifier(KekosoBlockModifier(highlighted: highlighted))
    }

    /// Мелкая капсула-бейдж вроде «soon» в сайдбаре: заливка токеном `badge`, а не системным
    /// `.quaternary` — системный стиль не отличает High Contrast и не связан с брендовой
    /// палитрой, а бейдж достаточно заметен, чтобы это было видно.
    ///
    /// `tone` отличает пометку от состояния: `.active` красит бейдж зелёным (`success`), и
    /// это единственное место интерфейса, где цвет говорит «вот это работает прямо сейчас».
    func kekosoBadge(tone: KekosoTheme.BadgeTone = .neutral) -> some View {
        modifier(KekosoBadgeModifier(tone: tone))
    }

    /// Фон области содержимого главного окна. Только содержимое, не сайдбар: сайдбар остаётся
    /// на системном материале, чтобы сохранить стандартное поведение `NavigationSplitView`
    /// (просвечивание при скролле, поведение при сворачивании) — фирменный градиент нужен
    /// только там, где он был на онбординге, в области с самим контентом.
    ///
    /// Reduce Transparency его не касается: все три цвета градиента (`glow`, `ink`,
    /// `inkDeep`) в каталоге уже alpha 1.0 — под ним ничего не просвечивает и без системной
    /// настройки, менять здесь нечего.
    func kekosoContentBackground() -> some View {
        background(KekosoTheme.windowBackground)
    }
}
