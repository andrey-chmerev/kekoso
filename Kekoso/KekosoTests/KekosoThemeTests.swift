//
//  KekosoThemeTests.swift
//  KekosoTests
//

import AppKit
import Foundation
@testable import Kekoso
import SwiftUI
import Testing

/// Список токенов палитры, живущих в Asset Catalog — единый источник имён для обоих тестов,
/// чтобы при добавлении нового токена не забыть покрыть его проверкой.
/// `nonisolated`: список раскрывается макросом `@Test(arguments:)` в неизолированном
/// контексте, а глобальные значения в этом таргете по умолчанию изолированы `MainActor`
/// (`SWIFT_DEFAULT_ACTOR_ISOLATION`). Константа из строк неизменяема — снятие изоляции здесь
/// ничего не открывает наружу.
private nonisolated let kekosoColorTokens = [
    "KekosoInk", "KekosoSurface", "KekosoRaised", "KekosoStroke",
    "KekosoTextPrimary", "KekosoTextSecondary", "KekosoTextTertiary",
    "KekosoViolet", "KekosoBlue", "KekosoPeriwinkle",
    "KekosoWarning", "KekosoSuccess", "KekosoDanger",
    "KekosoBadge", "KekosoRecordDot", "KekosoRecordPulse", "KekosoChartGrid",
    "KekosoGlow", "KekosoInkDeep", "KekosoOnAccent", "KekosoControlFill"
]

/// `KekosoOnAccent` — единственный токен, у которого светлый вариант обязан совпадать с
/// тёмным. Он красит текст поверх акцентной заливки, а заливка насыщенная в обеих темах:
/// цвет здесь определяется тем, что лежит под ним, а не схемой окна. Ровно поэтому он
/// исключён и из проверок High Contrast — усиливать белый alpha 1.0 некуда.
private let kekosoSameInLightAndDark: Set<String> = ["KekosoOnAccent"]

/// `KekosoTextPrimary` — единственный токен без усиления в Dark High Contrast: он уже
/// максимально непрозрачный белый (alpha 1.0), поднимать контраст дальше некуда. Усиление
/// вместо этого приходит от фона (`Ink`/`Surface`/`Raised` темнее) и соседних текстовых
/// токенов, поэтому здесь честно проверяется совпадение, а не подделывается искусственное
/// различие.
private let kekosoUnchangedInDarkHighContrast: Set<String> = ["KekosoTextPrimary", "KekosoOnAccent"]

/// В светлой ветке у `KekosoTextPrimary` запас есть: базовый вариант — почти чёрный
/// `#1A1A20`, а High Contrast доводит его до чистого чёрного, поэтому исключений здесь пока
/// нет. Множество заведено отдельно от тёмного намеренно: «нечего усиливать» — свойство
/// конкретного варианта, а не токена целиком.
private let kekosoUnchangedInLightHighContrast: Set<String> = ["KekosoOnAccent"]

@Suite("Палитра темы")
struct KekosoThemeTests {
    @Test("каждый токен палитры резолвится из Asset Catalog", arguments: kekosoColorTokens)
    func tokenResolves(name: String) {
        #expect(NSColor(named: name) != nil)
    }

    /// Проверяет содержимое `Contents.json`, а не рантайм-резолюцию через `NSAppearance`.
    ///
    /// Симулировать High Contrast программно через
    /// `NSAppearance(named: .accessibilityHighContrastDarkAqua)` в этом окружении не выходит:
    /// когда системная настройка «Increase Contrast» физически выключена,
    /// `NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast == false`, и macOS тихо
    /// схлопывает такую именованную тему обратно в обычную `.darkAqua` — трейт контраста
    /// теряется на уровне ОС ещё до того, как до него доберётся каталог (проверено:
    /// `.bestMatch(from: [.darkAqua, .accessibilityHighContrastDarkAqua])` для такой темы
    /// возвращает `.darkAqua`). Гонять тест за реальным переключением accessibility в системе
    /// недопустимо — тест должен быть детерминированным независимо от настроек машины, на
    /// которой его запускают. Поэтому здесь читается сам файл набора — источник истины,
    /// который и заполняет билдер.
    @Test(
        "High Contrast Dark заполнен собственными значениями, а не скопирован из Dark",
        arguments: kekosoColorTokens
    )
    func highContrastDiffersFromDark(name: String) throws {
        let entries = try colorSetVariants(for: name)

        if kekosoUnchangedInDarkHighContrast.contains(name) {
            #expect(entries.dark == entries.darkHighContrast)
        } else {
            #expect(entries.dark != entries.darkHighContrast)
        }
    }

    /// Светлая тема — не «тёмная, которую система как-нибудь осветлит»: у каждого набора
    /// обязан быть собственный вариант `luminosity=light`, отличный от тёмного. Пока его нет,
    /// система берёт запись без appearances (она же тёмная), и в светлом окне фирменные
    /// поверхности остаются чёрными поверх светлого системного хрома.
    @Test(
        "Light заполнен собственными значениями, а не скопирован из Dark",
        arguments: kekosoColorTokens
    )
    func lightDiffersFromDark(name: String) throws {
        let entries = try colorSetVariants(for: name)

        if kekosoSameInLightAndDark.contains(name) {
            #expect(entries.light == entries.dark)
        } else {
            #expect(entries.light != entries.dark)
        }
    }

    /// Тот же контракт, что у тёмной ветки: Increase Contrast обязан приходить от системы
    /// бесплатно — а для этого вариант Light + High Contrast должен быть заполнен, а не
    /// повторять обычный Light.
    @Test(
        "Light High Contrast заполнен собственными значениями, а не скопирован из Light",
        arguments: kekosoColorTokens
    )
    func lightHighContrastDiffersFromLight(name: String) throws {
        let entries = try colorSetVariants(for: name)

        if kekosoUnchangedInLightHighContrast.contains(name) {
            #expect(entries.light == entries.lightHighContrast)
        } else {
            #expect(entries.light != entries.lightHighContrast)
        }
    }

    /// `KekosoTheme.danger` и `SemanticTone` читаются здесь из nonisolated-контекста теста —
    /// именно так, как их будет читать чистая логика вьюхи. Если бы токены или `color(for:)`
    /// случайно оказались объявлены в обычном (не `nonisolated`) расширении, при
    /// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` эта строка не скомпилировалась бы.
    @Test("каждая семантическая роль резолвится в ожидаемый токен палитры")
    func semanticToneResolvesExpectedToken() {
        #expect(KekosoTheme.color(for: .normal) == KekosoTheme.textPrimary)
        #expect(KekosoTheme.color(for: .secondary) == KekosoTheme.textSecondary)
        #expect(KekosoTheme.color(for: .tertiary) == KekosoTheme.textTertiary)
        #expect(KekosoTheme.color(for: .warning) == KekosoTheme.warning)
        #expect(KekosoTheme.color(for: .danger) == KekosoTheme.danger)
        #expect(KekosoTheme.color(for: .success) == KekosoTheme.success)
        #expect(KekosoTheme.color(for: .accent) == KekosoTheme.blue)
    }

    @Test("warning, danger и success — три разных токена, а не один цвет на все три роли")
    func warningDangerSuccessAreDistinctColors() {
        #expect(KekosoTheme.warning != KekosoTheme.danger)
        #expect(KekosoTheme.warning != KekosoTheme.success)
        #expect(KekosoTheme.danger != KekosoTheme.success)
    }

    /// Единственная проверка, которая падает именно при перепутывании осей темы и контраста
    /// в парсере: варианты High Contrast у светлой и тёмной ветки обязаны различаться.
    ///
    /// Проверки «вариант против своей базы» этого не ловят. Если `highContrastEntry` когда-
    /// нибудь упростят обратно до поиска по одному признаку `contrast=high`, обе ветки начнут
    /// возвращать первую подходящую запись — то есть тёмную, — и `lightHighContrastDiffersFromLight`
    /// всё равно останется зелёным: тёмный контрастный вариант почти всегда отличается от
    /// светлой базы. На экране при этом Light + High Contrast красился бы значениями
    /// Dark + High Contrast.
    @Test(
        "High Contrast светлой и тёмной ветки — разные значения, а не одна запись дважды",
        arguments: kekosoColorTokens
    )
    func highContrastBranchesDiffer(name: String) throws {
        let entries = try colorSetVariants(for: name)

        if kekosoSameInLightAndDark.contains(name) {
            #expect(entries.darkHighContrast == entries.lightHighContrast)
        } else {
            #expect(entries.darkHighContrast != entries.lightHighContrast)
        }
    }

    /// Роль «текст поверх акцентной заливки» обязана оставаться отдельным токеном: если её
    /// однажды снова сведут к `textPrimary`, подпись главной кнопки в светлой теме станет
    /// тёмной на насыщенном фиолетовом — тот самый регресс, ради которого токен и заведён.
    @Test("onAccent — отдельный токен, а не псевдоним textPrimary")
    func onAccentIsDistinctFromTextPrimary() {
        #expect(KekosoTheme.onAccent != KekosoTheme.textPrimary)
    }

    // MARK: - Reduce Transparency

    /// R11/R12: без Reduce Transparency обычная карточка полупрозрачна, а подсвеченная
    /// (перетаскивание файла в зону) залита полностью. Альфа обычной карточки снижена с 0.55
    /// до 0.3 ради стекла кнопок на ней: непрозрачной подложке стеклу нечего преломлять.
    @Test("blockFill без Reduce Transparency: обычная карточка полупрозрачна, подсвеченная — нет")
    func blockFillIsTranslucentWhenReduceTransparencyOff() {
        let quiet = KekosoTheme.blockFill(reduceTransparency: false, highlighted: false)
        let full = KekosoTheme.blockFill(reduceTransparency: false, highlighted: true)
        #expect(quiet == KekosoTheme.raised.opacity(0.3))
        #expect(full == KekosoTheme.raised.opacity(1))
    }

    /// R11/R12: при включённом Reduce Transparency заливка блока непрозрачна независимо от
    /// `highlighted` — иначе текст поверх полупрозрачной плашки терял бы читаемость ровно в
    /// том случае, ради которого настройка и существует.
    @Test("blockFill при включённом Reduce Transparency всегда непрозрачна")
    func blockFillOpaqueWhenReduceTransparencyOn() {
        #expect(KekosoTheme.blockFill(reduceTransparency: true, highlighted: false) == KekosoTheme.raised.opacity(1))
        #expect(KekosoTheme.blockFill(reduceTransparency: true, highlighted: true) == KekosoTheme.raised.opacity(1))
    }

    /// R11/R12: `badgeFill` при выключенной настройке — прежний полупрозрачный `badge`
    /// (alpha 0.1 в каталоге), при включённой — непрозрачный `raised`, а не `badge` с
    /// накрученной сверху альфой (умножение альфы не спасает: 0.1 остаётся 0.1 * что угодно
    /// ≤ 1, а не 1).
    @Test("badgeFill переключается между badge и raised по настройке Reduce Transparency")
    func badgeFillSwitchesTokenByReduceTransparency() {
        #expect(KekosoTheme.badgeFill(reduceTransparency: false) == KekosoTheme.badge)
        #expect(KekosoTheme.badgeFill(reduceTransparency: true) == KekosoTheme.raised)
    }

    /// Бейдж активной модели — единственный в интерфейсе, который сообщает работающее
    /// состояние, а не просто помечает. Серым он отвечал на вопрос «какая модель сейчас
    /// работает» ровно так же незаметно, как соседние «soon» и «this Mac».
    @Test("активный бейдж красится зелёным, нейтральный остаётся прежним")
    func activeBadgeUsesSuccessTone() {
        #expect(KekosoTheme.badgeForeground(tone: .active) == KekosoTheme.success)
        #expect(KekosoTheme.badgeForeground(tone: .neutral) == nil)
        #expect(KekosoTheme.badgeFill(reduceTransparency: false, tone: .active)
            == KekosoTheme.success.opacity(KekosoTheme.activeBadgeFillOpacity))
        #expect(KekosoTheme.badgeFill(reduceTransparency: false, tone: .neutral) == KekosoTheme.badge)
    }

    /// Точка состояния выравнивается по центру строчных букв (x-height).
    ///
    /// Слово в бейдже набрано в нижнем регистре, и середину слова глаз видит там, где середина
    /// у «a» и «c». Центр строки, который `VerticalAlignment.center` берёт по умолчанию, стоит
    /// выше — в строку заложены выносные, которых в слове может не быть, — и точка из-за этого
    /// висела над текстом.
    @Test("точка бейджа поднята над базовой линией на половину строчной высоты")
    func badgeDotSitsAtXHeightCentre() {
        let font = NSFont.systemFont(ofSize: KekosoBadgeMetrics.fontSize, weight: .semibold)

        #expect(KekosoBadgeMetrics.dotCenterAboveBaseline == font.xHeight / 2)
    }

    /// Два ориентира, по которым выравнивать нельзя, — и оба выше выбранного. Тест
    /// удерживает именно это отношение: если однажды точка снова поедет вверх, разница
    /// будет видна здесь, а не только глазом на карточке.
    @Test("центр строки и центр прописных стоят выше выбранного ориентира")
    func rejectedAlignmentsSitHigher() {
        let font = NSFont.systemFont(ofSize: KekosoBadgeMetrics.fontSize, weight: .semibold)
        let lineCentreAboveBaseline = (font.ascender + font.descender) / 2

        #expect(KekosoBadgeMetrics.dotCenterAboveBaseline < font.capHeight / 2)
        #expect(KekosoBadgeMetrics.dotCenterAboveBaseline < lineCentreAboveBaseline)
    }

    /// Зелёный бейдж обязан оставаться читаемым во всех четырёх вариантах темы, а не только
    /// в тёмной, где его и рисовали. Порог — 4.5:1 (WCAG AA для мелкого текста); бейдж набран
    /// девятью пунктами, поблажки для крупного шрифта здесь не действуют.
    ///
    /// Проверка идёт по исходным `Contents.json`, потому что важно именно то, что увидит
    /// человек: зелёный текст на полупрозрачной зелёной подложке, лежащей на карточке, которая
    /// сама полупрозрачна над фоном окна.
    @Test("зелёный текст активного бейджа читается на своей подложке во всех вариантах темы")
    func activeBadgeTextStaysReadable() throws {
        let success = try colorSetVariants(for: "KekosoSuccess")
        let raised = try colorSetVariants(for: "KekosoRaised")
        let ink = try colorSetVariants(for: "KekosoInk")

        let variants: [(String, KeyPath<ColorSetVariants, RGBAComponents>)] = [
            ("dark", \.dark),
            ("dark high contrast", \.darkHighContrast),
            ("light", \.light),
            ("light high contrast", \.lightHighContrast)
        ]

        for (name, keyPath) in variants {
            let text = rgba(success[keyPath: keyPath])
            // Карточка: `blockFill` кладёт `raised` с альфой 0.3 на фон окна.
            let card = blend(rgba(raised[keyPath: keyPath]).withAlpha(0.3), over: rgba(ink[keyPath: keyPath]))
            let fill = blend(text.withAlpha(KekosoTheme.activeBadgeFillOpacity), over: card)

            let ratio = contrastRatio(text, fill)
            #expect(ratio >= 4.5, "\(name): контраст зелёного текста на подложке бейджа \(ratio)")
        }
    }

    /// Под Reduce Transparency подложка обязана стать непрозрачной у обоих тонов — но зелёным
    /// бейдж остаться обязан: цвет там несёт текст, и терять его вместе с прозрачностью
    /// значило бы отнимать смысл у настройки доступности.
    @Test("Reduce Transparency делает подложку непрозрачной, не забирая зелёный текст")
    func reduceTransparencyKeepsTheActiveColor() {
        #expect(KekosoTheme.badgeFill(reduceTransparency: true, tone: .active) == KekosoTheme.raised)
        #expect(KekosoTheme.badgeFill(reduceTransparency: true, tone: .neutral) == KekosoTheme.raised)
        #expect(KekosoTheme.badgeForeground(tone: .active) == KekosoTheme.success)
    }
}

// MARK: - Чтение исходного Contents.json

/// Компоненты цвета ровно в том виде, в котором их пишет билдер — сравниваются как строки,
/// без парсинга hex/decimal: если хотя бы один символ отличается, набор не скопирован.
private struct RGBAComponents: Equatable, Decodable {
    let red: String
    let green: String
    let blue: String
    let alpha: String
}

/// Значение цвета внутри записи набора. Объявлено рядом с `ColorSetFile`, а не вложено в
/// `Entry`: третий уровень вложенности запрещён линтером проекта.
private struct ColorValue: Decodable {
    let components: RGBAComponents
}

private struct ColorSetFile: Decodable {
    struct Appearance: Decodable {
        let appearance: String
        let value: String
    }

    struct Entry: Decodable {
        let appearances: [Appearance]?
        let color: ColorValue
    }

    let colors: [Entry]
}

private enum ColorSetReadError: Error {
    case missingAppearanceEntry(name: String, appearance: String)
}

/// Каталог темы — сосед тестовой цели в исходниках: `KekosoTests/../Kekoso/Assets.xcassets`.
/// Путь считается от `#filePath` этого файла, а не от бандла — источник истины здесь именно
/// исходный `Contents.json`, который правит билдер, а не то, что успел скомпилировать Xcode.
private func assetsCatalogURL() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Kekoso/Assets.xcassets")
}

/// Четыре варианта одного набора, которые проверяют тесты. Запись без `appearances`
/// (universal) сюда не попадает намеренно: это fallback для контекстов без темы, и его
/// совпадение с тёмным вариантом — не ошибка, а осознанное поведение.
private struct ColorSetVariants {
    let dark: RGBAComponents
    let darkHighContrast: RGBAComponents
    let light: RGBAComponents
    let lightHighContrast: RGBAComponents
}

/// Ищет запись ровно с одним признаком `luminosity` заданного значения — то есть базовый
/// вариант темы без контрастной надстройки.
private func baseEntry(in file: ColorSetFile, luminosity: String) -> ColorSetFile.Entry? {
    file.colors.first { entry in
        guard let appearances = entry.appearances, appearances.count == 1 else { return false }
        return appearances[0].appearance == "luminosity" && appearances[0].value == luminosity
    }
}

/// Ищет запись, где сошлись обе оси: нужная светлота и повышенный контраст.
///
/// Проверять обе оси обязательно. Пока вариантов High Contrast был один, хватало поиска по
/// `contrast=high` — с появлением светлой ветки таких записей в файле две, и поиск по одному
/// признаку вернул бы ту, что раньше лежит в массиве, то есть сравнивал бы тёмный вариант со
/// светлым и молча проходил.
private func highContrastEntry(in file: ColorSetFile, luminosity: String) -> ColorSetFile.Entry? {
    file.colors.first { entry in
        guard let appearances = entry.appearances else { return false }
        let matchesLuminosity = appearances.contains {
            $0.appearance == "luminosity" && $0.value == luminosity
        }
        let matchesContrast = appearances.contains { $0.appearance == "contrast" && $0.value == "high" }
        return matchesLuminosity && matchesContrast
    }
}

/// Достаёт из `{name}.colorset/Contents.json` компоненты всех четырёх вариантов темы.
/// Отсутствие любого из них — ошибка теста, а не пустое значение: незаполненный слот
/// означает, что система в этой теме возьмёт universal-запись, и набор «сработает» тёмным
/// цветом там, где ожидался светлый.
private func colorSetVariants(for name: String) throws -> ColorSetVariants {
    let url = assetsCatalogURL().appendingPathComponent("\(name).colorset/Contents.json")
    let data = try Data(contentsOf: url)
    let file = try JSONDecoder().decode(ColorSetFile.self, from: data)

    func require(_ entry: ColorSetFile.Entry?, _ appearance: String) throws -> RGBAComponents {
        guard let entry else {
            throw ColorSetReadError.missingAppearanceEntry(name: name, appearance: appearance)
        }
        return entry.color.components
    }

    return ColorSetVariants(
        dark: try require(baseEntry(in: file, luminosity: "dark"), "luminosity=dark"),
        darkHighContrast: try require(
            highContrastEntry(in: file, luminosity: "dark"),
            "luminosity=dark + contrast=high"
        ),
        light: try require(baseEntry(in: file, luminosity: "light"), "luminosity=light"),
        lightHighContrast: try require(
            highContrastEntry(in: file, luminosity: "light"),
            "luminosity=light + contrast=high"
        )
    )
}

// MARK: - Контраст (WCAG)

/// Цвет с числовыми компонентами — в отличие от `RGBAComponents`, который сравнивает строки.
/// Нужен там, где проверяется не «скопировано ли значение», а как цвет выглядит.
private struct RGBAValue {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    func withAlpha(_ alpha: Double) -> RGBAValue {
        RGBAValue(red: red, green: green, blue: blue, alpha: alpha)
    }
}

/// Разбирает компоненты набора: билдер пишет их либо как `0xFF`, либо как десятичную долю.
private func rgba(_ components: RGBAComponents) -> RGBAValue {
    func channel(_ raw: String) -> Double {
        if raw.hasPrefix("0x"), let value = UInt8(raw.dropFirst(2), radix: 16) {
            return Double(value) / 255
        }
        return Double(raw) ?? 0
    }
    return RGBAValue(
        red: channel(components.red),
        green: channel(components.green),
        blue: channel(components.blue),
        alpha: channel(components.alpha)
    )
}

/// Кладёт полупрозрачный цвет на непрозрачный — то же, что делает компоновщик на экране.
private func blend(_ top: RGBAValue, over bottom: RGBAValue) -> RGBAValue {
    RGBAValue(
        red: top.red * top.alpha + bottom.red * (1 - top.alpha),
        green: top.green * top.alpha + bottom.green * (1 - top.alpha),
        blue: top.blue * top.alpha + bottom.blue * (1 - top.alpha),
        alpha: 1
    )
}

/// Относительная яркость по WCAG 2.1.
private func relativeLuminance(_ color: RGBAValue) -> Double {
    func linear(_ channel: Double) -> Double {
        channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
}

/// Коэффициент контраста по WCAG 2.1: от 1 (не различить) до 21 (чёрное на белом).
private func contrastRatio(_ first: RGBAValue, _ second: RGBAValue) -> Double {
    let lighter = max(relativeLuminance(first), relativeLuminance(second))
    let darker = min(relativeLuminance(first), relativeLuminance(second))
    return (lighter + 0.05) / (darker + 0.05)
}
