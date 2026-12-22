//
//  RecordingWindowLogic.swift
//  Kekoso
//

import CoreGraphics
import Foundation

/// Чистые решения о том, что показывает окно записи в выбранном человеком виде (R1).
///
/// Здесь живёт не только «показывать ли окно и какого размера», но и состав панели —
/// есть ли в ней кнопки и подсказка клавиши. Причина та же, по которой у оформления есть
/// `AppearanceLogic`: `RecordingPanelView` рендером не проверить, а решение «в mini нет
/// кнопок» проверить надо, и оно не должно жить единственной копией внутри `body`.
///
/// Стиль читает сама панель в момент показа (`RecordingPanel.show`), поэтому
/// `RecordingPanelPresenting` и `DictationCoordinator` о видах окна не знают вовсе: выбор
/// оформления — не дело конвейера распознавания.
nonisolated enum RecordingWindowLogic {
    /// Куда уходит ненавязчивое уведомление (подмена микрофона, смена устройства посреди
    /// записи). Маршрут определяется не тем, видно ли окно, а тем, есть ли в нём место для
    /// текста: в `.none` панели нет вовсе, а в `.mini` по требованию R4 нет ни одной подписи —
    /// пилюля состоит из одной волны. В обоих случаях текст обязан уйти системным
    /// уведомлением, иначе он потеряется молча (AC8).
    enum NoticeRoute: Equatable {
        case inPanel
        case systemNotification
    }

    /// Порядок вариантов в настройках — от самого полного к пустому: так человек читает шкалу
    /// «сколько Kekoso показывает поверх моей работы» слева направо.
    static let ordered: [RecordingWindowStyle] = [.classic, .mini, .promo, .none]

    /// Размер классической панели — прежний, до появления настройки.
    private static let classicSize = CGSize(width: 280, height: 92)

    /// Размер пилюли. Ширина — волна (10 столбиков по 3 pt с зазором 3 pt = 57 pt) плюс поля,
    /// высота — та же волна с полями: пилюля не должна быть ничем, кроме волны.
    private static let miniSize = CGSize(width: 96, height: 44)

    /// Размер промо-пилюли: та же высота и та же волна, что у `mini`, плюс иконка 20 pt, подпись
    /// «kekoso.app» и зазоры между ними — ширина подобрана под подпись в системном шрифте 13 pt.
    private static let promoSize = CGSize(width: 208, height: 44)

    static func title(for style: RecordingWindowStyle) -> String {
        switch style {
        case .classic:
            return Localized.text("Classic")
        case .mini:
            return Localized.text("Mini")
        case .promo:
            return Localized.text("Promo")
        case .none:
            return Localized.text("None")
        }
    }

    /// Пилюля ли это — капсула без кнопок и подписей состояния. `promo` — та же пилюля, что
    /// `mini`, с брендом слева; всё, что решается формой (скругление, состав фаз), решается
    /// здесь одним ответом, а не двумя проверками `== .mini || == .promo` по вьюхам.
    static func isPill(_ style: RecordingWindowStyle) -> Bool {
        style == .mini || style == .promo
    }

    /// Показывает ли пилюля иконку приложения и подпись «kekoso.app». Только `promo`: это
    /// единственный вид, чья задача — быть узнанным на чужом экране (в ролике, на демо).
    static func showsBrand(_ style: RecordingWindowStyle) -> Bool {
        style == .promo
    }

    /// Показывать ли окно вообще. `.none` — единственный вид, где ответ отрицательный, и он
    /// действует во всех фазах, включая подключение и распознавание (AC7).
    static func showsPanel(_ style: RecordingWindowStyle) -> Bool {
        style != .none
    }

    /// Размер окна панели. У `.none` он тоже валидный: окно создаётся один раз при сборке
    /// окружения и переиспользуется, а нулевой размер сломал бы позиционирование при
    /// переключении обратно на видимый вид.
    static func panelSize(for style: RecordingWindowStyle) -> CGSize {
        switch style {
        case .classic, .none:
            return classicSize
        case .mini:
            return miniSize
        case .promo:
            return promoSize
        }
    }

    /// Есть ли в панели кнопки `Stop` и `Cancel`. В `mini` их нет намеренно: запись
    /// останавливается хоткеем, отменяется `esc`, а мышью — пунктом в меню-баре, который
    /// доступен в любом виде окна.
    static func showsHints(_ style: RecordingWindowStyle) -> Bool {
        style == .classic
    }

    /// Есть ли в панели подсказка клавиши. Только в классическом виде — в пилюле для неё нет
    /// места, и она там не нужна: человек, выбравший `mini`, свой хоткей уже знает.
    static func showsKeycap(_ style: RecordingWindowStyle) -> Bool {
        style == .classic
    }

    /// Показывает ли этот вид текстовые подписи о состоянии — уведомление, что угодно словами
    /// о ходе записи. Только классический: `mini` по R4 состоит из одной волны, `promo` несёт
    /// лишь бренд (не подпись состояния — она там не поместится и не для того он), `none` не
    /// показывается.
    static func showsText(_ style: RecordingWindowStyle) -> Bool {
        style == .classic
    }

    static func noticeRoute(for style: RecordingWindowStyle) -> NoticeRoute {
        showsText(style) ? .inPanel : .systemNotification
    }
}
