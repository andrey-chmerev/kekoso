//
//  RecordingWindowLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("RecordingWindowLogic — четыре вида окна записи")
struct RecordingWindowLogicTests {
    /// AC7: `None` означает буквально «поверх чужих окон не появляется ничего» — окно не
    /// показывается ни в одной фазе, а не показывается пустым.
    @Test(
        "окно показывается во всех видах, кроме none",
        arguments: [
            (RecordingWindowStyle.classic, true),
            (RecordingWindowStyle.mini, true),
            (RecordingWindowStyle.promo, true),
            (RecordingWindowStyle.none, false)
        ]
    )
    func onlyNoneHidesThePanel(style: RecordingWindowStyle, shown: Bool) {
        #expect(RecordingWindowLogic.showsPanel(style) == shown)
    }

    @Test("классический вид сохраняет прежний размер панели — 280×92")
    func classicKeepsItsSize() {
        #expect(RecordingWindowLogic.panelSize(for: .classic) == CGSize(width: 280, height: 92))
    }

    /// AC4: пилюля обязана быть заметно меньше панели по обеим сторонам — иначе «mini»
    /// отличается от классики только составом, а не занимаемым местом.
    @Test("mini заметно меньше классического вида по обеим сторонам")
    func miniIsSmallerThanClassic() {
        let classic = RecordingWindowLogic.panelSize(for: .classic)
        let mini = RecordingWindowLogic.panelSize(for: .mini)

        #expect(mini.width < classic.width / 2)
        #expect(mini.height < classic.height)
        #expect(mini.width > mini.height, "пилюля — горизонтальная капсула, а не квадрат")
    }

    /// У скрытого окна размер всё равно спрашивают (окно создаётся заранее и переиспользуется),
    /// поэтому он обязан быть валидным, а не нулевым — нулевой `NSRect` роняет позиционирование.
    @Test("у none размер остаётся валидным — окно живёт, просто не показывается")
    func noneStillHasAUsableSize() {
        let size = RecordingWindowLogic.panelSize(for: .none)

        #expect(size.width > 0)
        #expect(size.height > 0)
    }

    /// R4: в mini нет ни кнопок, ни подсказки клавиши — остановка идёт хоткеем, esc или
    /// пунктом меню-бара. Состав панели решается здесь, а не в вёрстке: вью рендером не
    /// проверить, а решение — можно.
    @Test(
        "кнопки Stop/Cancel и подсказка клавиши есть только в классическом виде",
        arguments: [
            (RecordingWindowStyle.classic, true),
            (RecordingWindowStyle.mini, false),
            (RecordingWindowStyle.promo, false),
            (RecordingWindowStyle.none, false)
        ]
    )
    func hintsAndKeycapBelongToClassicOnly(style: RecordingWindowStyle, present: Bool) {
        #expect(RecordingWindowLogic.showsHints(style) == present)
        #expect(RecordingWindowLogic.showsKeycap(style) == present)
        #expect(RecordingWindowLogic.showsText(style) == present)
    }

    /// AC8: там, где подписи под волной нет, уведомление о подмене микрофона обязано уйти в
    /// Notification Center — иначе оно потеряется молча. Подписи нет в двух видах: в `none`
    /// нет самой панели, в `mini` по R4 нет ни одного слова.
    @Test(
        "уведомление идёт в панель только там, где панель показывает текст",
        arguments: [
            (RecordingWindowStyle.classic, RecordingWindowLogic.NoticeRoute.inPanel),
            (RecordingWindowStyle.mini, RecordingWindowLogic.NoticeRoute.systemNotification),
            (RecordingWindowStyle.promo, RecordingWindowLogic.NoticeRoute.systemNotification),
            (RecordingWindowStyle.none, RecordingWindowLogic.NoticeRoute.systemNotification)
        ]
    )
    func noticeFollowsThePanel(style: RecordingWindowStyle, route: RecordingWindowLogic.NoticeRoute) {
        #expect(RecordingWindowLogic.noticeRoute(for: style) == route)
    }

    @Test("порядок вариантов в настройках: classic, mini, promo, none — от полного к пустому")
    func orderedGoesFromFullToEmpty() {
        #expect(RecordingWindowLogic.ordered == [.classic, .mini, .promo, .none])
        #expect(RecordingWindowLogic.ordered.count == RecordingWindowStyle.allCases.count)
    }

    @Test("у каждого вида своя непустая подпись")
    func everyStyleHasItsOwnTitle() {
        let titles = RecordingWindowLogic.ordered.map(RecordingWindowLogic.title(for:))

        #expect(titles == ["Classic", "Mini", "Promo", "None"])
        #expect(Set(titles).count == titles.count)
    }

    // MARK: - Promo: та же пилюля, что mini, плюс бренд

    @Test("пилюля — mini и promo; классика и none — нет")
    func pillIsMiniAndPromo() {
        #expect(!RecordingWindowLogic.isPill(.classic))
        #expect(RecordingWindowLogic.isPill(.mini))
        #expect(RecordingWindowLogic.isPill(.promo))
        #expect(!RecordingWindowLogic.isPill(.none))
    }

    @Test("бренд (иконка и kekoso.app) показывает только promo")
    func onlyPromoShowsBrand() {
        for style in RecordingWindowStyle.allCases {
            #expect(RecordingWindowLogic.showsBrand(style) == (style == .promo))
        }
    }

    /// Promo — та же высота, что mini (та же волна, та же капсула), но шире: иконке и подписи
    /// нужно место. При этом заметно уже классической панели — это всё ещё пилюля.
    @Test("promo той же высоты, что mini, шире её, но уже классики")
    func promoIsAWiderMini() {
        let mini = RecordingWindowLogic.panelSize(for: .mini)
        let promo = RecordingWindowLogic.panelSize(for: .promo)
        let classic = RecordingWindowLogic.panelSize(for: .classic)

        #expect(promo.height == mini.height)
        #expect(promo.width > mini.width)
        #expect(promo.width < classic.width)
    }
}
