import AppKit
import SwiftUI
import Testing
@testable import Kekoso

@Suite("Геккон — согласованные шаги")
struct GeckoGaitTests {
    @Test("Диагональные лапы шагают вместе, стопы остаются ниже тела")
    func diagonalSteps() {
        for tick in 0..<240 {
            let phase = Double(tick) / 240 * .pi * 2
            let legs = (0..<4).map { GeckoGaitLogic.leg(index: $0, phase: phase) }
            #expect(legs[0].lift == legs[3].lift)
            #expect(legs[1].lift == legs[2].lift)
            #expect(legs[0].lift == 0 || legs[1].lift == 0)
            for leg in legs {
                #expect(leg.foot.y > leg.anchor.y)
                #expect(leg.foot.x > 0 && leg.foot.x < 1)
            }
        }
    }

    @Test("На опоре стопа идёт назад, при переносе приподнимается и возвращается вперёд")
    func stanceAndSwing() {
        let planted = [0.1, 0.3, 0.5].map { GeckoGaitLogic.leg(index: 0, phase: $0 * .pi * 2) }
        #expect(planted.allSatisfy { $0.lift == 0 })
        #expect(planted[0].foot.x > planted[1].foot.x && planted[1].foot.x > planted[2].foot.x)
        let swing = GeckoGaitLogic.leg(index: 0, phase: 0.81 * .pi * 2)
        #expect(swing.lift > 0.99)
        #expect(swing.foot.y < planted[0].foot.y)
    }

    @Test("У разворота шаг плавно замедляется и сохраняет непрерывную фазу")
    func turnSlowsSteps() {
        let turn = RecordingMascotCharacter.gecko.halfWalkDuration
        let epsilon = 0.001
        let before = GeckoGaitLogic.phase(elapsed: turn - epsilon)
        let edge = GeckoGaitLogic.phase(elapsed: turn)
        let after = GeckoGaitLogic.phase(elapsed: turn + epsilon)
        #expect(abs(edge - before) < 0.0001)
        #expect(abs(after - edge) < 0.0001)
        #expect(abs((edge - before) - (after - edge)) < 0.000001)
        #expect(GeckoGaitLogic.phase(elapsed: -1) == GeckoGaitLogic.phase(elapsed: 0))
    }

    @MainActor
    @Test("Кадры походки отрисовываются целиком и меняются в течение шага")
    func renderedWalk() throws {
        let times = [0.0, 0.55, 0.72, 0.9, 1.05, 1.2, 1.4, 1.65]
        let frames = try times.map { elapsed in
            let renderer = ImageRenderer(content: RecordingMascotCharacterView(
                character: .gecko, size: 30, elapsed: elapsed
            ))
            renderer.scale = 4
            let image = try #require(renderer.cgImage)
            #expect(image.width == 120 && image.height == 120)
            return image
        }
        let first = try #require(NSBitmapImageRep(cgImage: frames[0]).representation(using: .png, properties: [:]))
        let next = try #require(NSBitmapImageRep(cgImage: frames[3]).representation(using: .png, properties: [:]))
        #expect(first != next)

        // Контактный лист хранится в результате прогона для визуальной проверки маленького спрайта.
        let context = try #require(CGContext(data: nil, width: 960, height: 120, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 960, height: 120))
        for (index, frame) in frames.enumerated() {
            context.draw(frame, in: CGRect(x: index * 120, y: 0, width: 120, height: 120))
        }
        let sheet = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        let png = try #require(sheet.representation(using: .png, properties: [:]))
        Attachment.record(png, named: "gecko-walk.png")
    }
}
