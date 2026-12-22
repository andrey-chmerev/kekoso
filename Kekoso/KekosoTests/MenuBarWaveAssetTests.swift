//
//  MenuBarWaveAssetTests.swift
//  KekosoTests
//

import AppKit
import Testing
@testable import Kekoso

/// Ассет иконки строки меню (R7, AC10).
///
/// Проверяется именно ассет, а не отрисовка: имя, шаблонность и пропорции — три вещи, которые
/// ломаются молча. Пропавший ассет дал бы пустое место в строке меню, снятая шаблонность —
/// чёрную картинку на тёмной теме, а квадратные пропорции значили бы, что в ассет уехал
/// логотип целиком вместе с корпусом, а не одна волна.
@Suite("Ассет волны для строки меню")
struct MenuBarWaveAssetTests {
    @Test("ассет MenuBarWave есть в каталоге и приходит шаблонным")
    func assetExistsAndIsTemplate() throws {
        let image = try #require(
            NSImage(named: MenuBarIconLogic.assetName),
            "ассет \(MenuBarIconLogic.assetName) не найден в Assets.xcassets"
        )

        #expect(image.isTemplate, "иконка строки меню обязана быть шаблонной — цвет выбирает система")
    }

    /// Волна из логотипа шире, чем выше (у неё восемь капсул в ряд). Квадрат здесь означал бы,
    /// что вырезали не волну, а весь логотип вместе с чёрной подложкой.
    @Test("в ассете именно волна, а не логотип целиком: ширина заметно больше высоты")
    func assetIsTheWaveNotTheWholeLogo() throws {
        let image = try #require(NSImage(named: MenuBarIconLogic.assetName))

        #expect(image.size.height > 0)
        #expect(image.size.width > image.size.height)
        #expect(image.size.width / image.size.height < 2)
    }
}

/// Отрисовка иконки строки меню (R7–R9).
///
/// Проверяется то, что нельзя увидеть в чистой логике: шаблонность результата и его реальный
/// цвет. Оба свойства ломаются молча — система красит шаблонную картинку сама, и красный
/// пропал бы, не уронив ни одного другого теста.
@MainActor
@Suite("Иконка строки меню (MenuBarIcon)")
struct MenuBarIconRenderingTests {
    /// Ищет самый насыщенный пиксель картинки — по нему и судим о цвете силуэта: волна
    /// занимает малую часть кадра, и среднее по всем пикселям было бы почти прозрачным.
    private func brightestOpaqueColor(of image: NSImage) throws -> NSColor {
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        var best: NSColor?
        for column in 0..<rep.pixelsWide {
            for row in 0..<rep.pixelsHigh {
                guard let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB),
                      color.alphaComponent > 0.9 else { continue }
                guard let current = best else {
                    best = color
                    continue
                }
                if color.redComponent > current.redComponent {
                    best = color
                }
            }
        }
        return try #require(best, "в картинке нет ни одного непрозрачного пикселя")
    }

    @Test("в покое иконка шаблонная — цвет выбирает система под тему строки меню")
    func idleIconStaysTemplate() throws {
        let icon = try #require(MenuBarIcon.image(for: .idle))

        #expect(icon.isTemplate)
    }

    /// AC11 и Research Flag research.md: система перекрашивает шаблонную картинку сама, и если
    /// у красной иконки останется `isTemplate`, красный просто не доедет до строки меню.
    @Test("во время записи иконка действительно красная и уже не шаблонная")
    func recordingIconIsRedAndNotTemplate() throws {
        let icon = try #require(MenuBarIcon.image(for: .recording))

        #expect(!icon.isTemplate, "у шаблонной картинки цвет выбирает система — красный был бы стёрт")

        let color = try brightestOpaqueColor(of: icon)
        #expect(color.redComponent > 0.6)
        #expect(color.redComponent > color.greenComponent)
        #expect(color.redComponent > color.blueComponent)
    }

    /// AC12: распознавание не гуляет по собственному цвету и уж точно не горит красным —
    /// это та же шаблонная волна, только приглушённая, и красит её система под тему строки
    /// меню. Проверяется и то, и другое: шаблонность (значит, цвет не наш) и меньшая
    /// плотность заливки по сравнению с покоем (значит, состояние различимо глазом).
    @Test("распознавание — та же шаблонная волна, только приглушённая")
    func processingIconIsAMutedTemplate() throws {
        let processing = try #require(MenuBarIcon.image(for: .processing))
        let idle = try #require(MenuBarIcon.image(for: .idle))

        #expect(processing.isTemplate, "цвет на строке меню выбирает система, а не приложение")
        #expect(try coverage(of: processing) < coverage(of: idle) * 0.8)
        #expect(try coverage(of: processing) > 0, "приглушённая иконка не должна исчезать вовсе")
    }

    /// Суммарная непрозрачность картинки — сколько «краски» в ней есть. Для шаблонных
    /// картинок это единственная измеримая разница между покоем и приглушённым состоянием:
    /// цвета в них нет вовсе, только альфа.
    private func coverage(of image: NSImage) throws -> Double {
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        var total = 0.0
        for column in 0..<rep.pixelsWide {
            for row in 0..<rep.pixelsHigh {
                total += Double(rep.colorAt(x: column, y: row)?.alphaComponent ?? 0)
            }
        }
        return total
    }

    /// Цвет записи обязан резолвиться при каждой отрисовке, а не запекаться в битмап при
    /// первом показе: `KekosoRecordDot` объявляет пять вариантов под тему и высокий контраст,
    /// и запечённая картинка застряла бы в том, что действовал при первом показе.
    @Test("красная иконка перерисовывает себя, а не хранит готовый битмап")
    func recordingIconRedrawsItself() throws {
        let icon = try #require(MenuBarIcon.image(for: .recording))

        #expect(icon.representations.contains { $0 is NSCustomImageRep })
    }

    /// Строка меню — 24 pt (HIG); картинка обязана прийти в неё уже нужного размера, потому
    /// что `MenuBarExtra` кастовый ассет сам не масштабирует.
    @Test("иконка приходит высотой 18 pt, с сохранёнными пропорциями волны")
    func iconIsSizedForTheMenuBar() throws {
        let icon = try #require(MenuBarIcon.image(for: .idle))
        let asset = try #require(NSImage(named: MenuBarIconLogic.assetName))

        #expect(icon.size.height == MenuBarIconLogic.height)
        let expectedWidth = asset.size.width / asset.size.height * MenuBarIconLogic.height
        #expect(abs(icon.size.width - expectedWidth) < 0.5)
    }
}
