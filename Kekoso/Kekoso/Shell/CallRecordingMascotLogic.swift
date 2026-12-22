import CoreGraphics
import Foundation

nonisolated enum CallRecordingMascotLogic {
    struct Screen {
        let frame: CGRect
        let visibleFrame: CGRect
        let safeAreaTop: CGFloat
        var notchCenterX: CGFloat?
        var notchWidth: CGFloat?
    }

    struct Layout: Equatable {
        let frame: CGRect
        let notchSize: CGSize

        /// Вся капсула лежит в одной строке с камерой, без нижнего продолжения.
        var contentFrame: CGRect {
            CGRect(origin: .zero, size: frame.size)
        }

        /// Системный индикатор macOS примыкает к правому краю: оставляем прозрачный зазор.
        var surfaceWidth: CGFloat { max(notchSize.width, frame.width - 16) }

        var statusCenterX: CGFloat {
            let cameraRight = frame.width / 2 + notchSize.width / 2
            return (cameraRight + surfaceWidth) / 2
        }
    }

    struct Pose: Equatable {
        let horizontal: CGFloat
        let bounce: CGFloat
        let tilt: Double
        let step: CGFloat
        let facesLeft: Bool
    }

    static let panelSize = CGSize(width: 328, height: 38)

    /// Чёлка встроенного дисплея остаётся ориентиром даже при работе на внешнем мониторе.
    static func screenIndex(in screens: [Screen], pointer: CGPoint) -> Int? {
        screens.firstIndex { $0.safeAreaTop > 0 }
            ?? screens.firstIndex { $0.frame.contains(pointer) }
            ?? screens.indices.first
    }

    static func panelFrame(on screen: Screen) -> CGRect {
        layout(on: screen).frame
    }

    static func layout(on screen: Screen) -> Layout {
        let hasNotch = screen.safeAreaTop > 0
        let bounds = screen.frame
        let cameraWidth = hasNotch ? min(screen.notchWidth ?? 180, bounds.width) : 0
        let height = hasNotch ? screen.safeAreaTop : min(28, max(24, bounds.maxY - screen.visibleFrame.maxY))
        let width = min(hasNotch ? cameraWidth + 108 : 200, bounds.width)
        let top = bounds.maxY - (hasNotch ? 0 : 2)
        let center = screen.notchCenterX ?? bounds.midX
        let frame = CGRect(
            x: max(bounds.minX, min(center - width / 2, bounds.maxX - width)),
            y: max(bounds.minY, top - height),
            width: width,
            height: min(height, bounds.height)
        )
        return Layout(frame: frame, notchSize: CGSize(width: cameraWidth, height: hasNotch ? height : 0))
    }

    /// Центральная маска гарантирует, что контент не окажется поверх физической камеры.
    static func visibleTracks(in layout: Layout) -> [CGRect] {
        guard layout.notchSize.width > 0 else { return [layout.contentFrame] }
        let side = max(0, (layout.frame.width - layout.notchSize.width) / 2)
        return [
            CGRect(x: 0, y: 0, width: side, height: layout.frame.height),
            CGRect(x: layout.frame.width - side, y: 0, width: side, height: layout.frame.height)
        ]
    }

    static func compactPose(
        elapsed: TimeInterval, reduceMotion: Bool, layout: Layout,
        character: RecordingMascotCharacter = .fluffy
    ) -> Pose {
        let lane = visibleTracks(in: layout).first ?? layout.contentFrame
        let laneWidth = min(54, lane.width)
        let spriteSize = min(30, layout.frame.height - 6)
        let lower = min(laneWidth / 2, spriteSize / 2 + 6)
        let upper = max(lower, laneWidth - spriteSize / 2 - 4)
        let midpoint = (lower + upper) / 2 - layout.frame.width / 2
        guard !reduceMotion else {
            return Pose(horizontal: midpoint, bounce: 0, tilt: 0, step: 0, facesLeft: false)
        }
        let time = max(0, elapsed)
        let phase = time * .pi / character.halfWalkDuration
        let horizontal = midpoint - (upper - lower) / 2 * CGFloat(cos(phase))
        let gait = sin((time + character.stepPhaseOffset) * .pi * 2 / character.stepDuration)
        let bounce: CGFloat = character == .fluffy ? 0.6 : 0.3
        return Pose(horizontal: horizontal, bounce: -CGFloat(abs(gait)) * bounce,
                    tilt: gait * (character == .gecko ? 1 : 1.5), step: CGFloat(gait), facesLeft: sin(phase) < 0)
    }

    static func octopusWave(elapsed: TimeInterval, tentacle: Int) -> CGFloat {
        let character = RecordingMascotCharacter.octopus
        return CGFloat(sin(
            (max(0, elapsed) + character.stepPhaseOffset) * .pi * 2 / character.stepDuration
                + Double(tentacle) * 0.9
        ))
    }

    /// Мягкая пульсация: лампочка тускнеет, но никогда не гаснет полностью.
    static func recordingOpacity(elapsed: TimeInterval, reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return 1 }
        return 0.675 + 0.175 * cos(max(0, elapsed) * .pi * 2 / 2.4)
    }
}
