import CoreGraphics
import Foundation

/// Фаза зависит от пройденного пути: у края дорожки лапы и хвост спокойно замедляются.
nonisolated enum GeckoGaitLogic {
    struct Leg {
        let anchor: CGPoint
        let knee: CGPoint
        let foot: CGPoint
        let isFar: Bool
        let lift: CGFloat
    }

    static func phase(elapsed: TimeInterval) -> Double {
        let passage = max(0, elapsed) / RecordingMascotCharacter.gecko.halfWalkDuration
        let progress = passage - floor(passage)
        return (floor(passage) * 3 + (1 - cos(progress * .pi)) * 1.5) * .pi * 2
    }

    /// Передняя ближняя лапа шагает вместе с задней дальней, другая диагональ — следом.
    static func leg(index: Int, phase: Double) -> Leg {
        let front = index < 2
        let far = index.isMultiple(of: 2)
        let offset: Double = (index == 1 || index == 2) ? 0.5 : 0
        let cycle = phase / (.pi * 2) + offset
        let progress = cycle - floor(cycle)
        let stance = 0.62
        let stride: CGFloat
        let lift: CGFloat
        if progress < stance {
            stride = 1 - CGFloat(progress / stance) * 2
            lift = 0
        } else {
            let swing = (progress - stance) / (1 - stance)
            let eased = swing * swing * (3 - 2 * swing)
            stride = CGFloat(eased * 2 - 1)
            lift = CGFloat(pow(sin(swing * .pi), 2))
        }
        let anchor = CGPoint(x: front ? 0.55 : 0.28, y: front ? 0.59 : 0.64)
        let foot = CGPoint(x: (front ? 0.65 : 0.25) + stride * 0.055,
                           y: (far ? 0.77 : 0.87) - lift * 0.065)
        let knee = CGPoint(x: (front ? 0.51 : 0.16) + stride * 0.025,
                           y: far ? 0.70 : 0.78)
        return Leg(anchor: anchor, knee: knee, foot: foot, isFar: far, lift: lift)
    }
}
