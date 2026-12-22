import SwiftUI

/// Тело — прозрачный спрайт; конечности двигаются отдельно, сохраняя характер каждого героя.
struct RecordingMascotCharacterView: View {
    let character: RecordingMascotCharacter
    let size: CGFloat
    var elapsed: TimeInterval = 0
    var pose = CallRecordingMascotLogic.Pose(
        horizontal: 0, bounce: 0, tilt: 0, step: 0, facesLeft: false
    )

    var body: some View {
        Group {
            switch character {
            case .fluffy: fluffy
            case .octopus: octopus
            case .gecko: gecko
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(x: character.mirrorsSprite(movingLeft: pose.facesLeft) ? -1 : 1, y: 1)
    }

    private var fluffy: some View {
        ZStack {
            HStack(spacing: size * 0.17) {
                fluffyFoot.offset(y: pose.step)
                fluffyFoot.offset(y: -pose.step)
            }
            .offset(y: size * 0.32)
            sprite
                .rotationEffect(.degrees(pose.tilt))
                .offset(y: pose.bounce - 1)
        }
    }

    private var fluffyFoot: some View {
        Ellipse()
            .fill(KekosoTheme.violet.gradient)
            .frame(width: size * 0.21, height: size * 0.126)
    }

    private var octopus: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { index in
                tentacle(index: index)
                    .stroke(
                        KekosoTheme.octopusLimbs.gradient,
                        style: StrokeStyle(lineWidth: size * 0.095, lineCap: .round)
                    )
            }
            sprite
                .frame(width: size * 0.82, height: size * 0.82)
                .rotationEffect(.degrees(pose.tilt))
                .offset(y: -size * 0.08 + pose.bounce)
        }
    }

    private func tentacle(index: Int) -> Path {
        let wave = CallRecordingMascotLogic.octopusWave(elapsed: elapsed, tentacle: index)
        return Path { path in
            if index < 2 {
                let left = index == 0
                path.move(to: point(left ? 0.36 : 0.64, 0.42))
                path.addQuadCurve(
                    to: point(left ? 0.12 : 0.88, 0.09 + wave * 0.025),
                    control: point(left ? 0.04 : 0.96, 0.34 + wave * 0.05)
                )
            } else {
                let rank = CGFloat(index - 2) / 5
                let tip = 0.08 + rank * 0.84
                path.move(to: point(0.28 + rank * 0.44, 0.48))
                path.addCurve(
                    to: point(tip + wave * 0.035, 0.84 + abs(wave) * 0.07),
                    control1: point(tip, 0.65 + wave * 0.05),
                    control2: point(tip + (index.isMultiple(of: 2) ? -0.08 : 0.08), 0.92)
                )
            }
        }
    }

    private var gecko: some View {
        let phase = GeckoGaitLogic.phase(elapsed: elapsed)
        return ZStack {
            ForEach([0, 2], id: \.self) { index in
                geckoLeg(index: index, phase: phase).opacity(0.65)
            }
            geckoTail(phase: phase)
                .fill(KekosoTheme.geckoLimbs.gradient)
            sprite
            ForEach([3, 1], id: \.self) { index in
                geckoLeg(index: index, phase: phase)
            }
        }
        .rotationEffect(.degrees(sin(phase) * 0.8), anchor: UnitPoint(x: 0.4, y: 0.65))
        .offset(y: -size * CGFloat(1 - cos(phase * 2)) * 0.004)
    }

    private func geckoLeg(index: Int, phase: Double) -> some View {
        let leg = GeckoGaitLogic.leg(index: index, phase: phase)
        let palm = point(leg.foot.x, leg.foot.y)
        return ZStack {
            Path { path in
                path.move(to: point(leg.anchor.x, leg.anchor.y))
                path.addQuadCurve(to: palm, control: point(leg.knee.x, leg.knee.y))
                for toe in -1...1 {
                    path.move(to: palm)
                    path.addQuadCurve(
                        to: point(leg.foot.x + 0.04 + CGFloat(toe) * 0.022,
                                  leg.foot.y + CGFloat(toe) * 0.025),
                        control: point(leg.foot.x + 0.025, leg.foot.y + CGFloat(toe) * 0.012)
                    )
                }
            }
            .stroke(KekosoTheme.geckoLimbs.gradient,
                    style: StrokeStyle(lineWidth: size * (leg.isFar ? 0.043 : 0.055),
                                       lineCap: .round, lineJoin: .round))
        }
    }

    private func geckoTail(phase: Double) -> Path {
        let wave = CGFloat(sin(phase - 0.6)) * 0.025
        return Path { path in
            path.move(to: point(0.22, 0.56))
            path.addCurve(to: point(0.07, 0.44 + wave),
                          control1: point(0.08, 0.64), control2: point(0.025, 0.58 + wave))
            path.addQuadCurve(to: point(0.17, 0.38 + wave), control: point(0.085, 0.35 + wave))
            path.addQuadCurve(to: point(0.105, 0.46 + wave), control: point(0.10, 0.39 + wave))
            path.addCurve(to: point(0.24, 0.65),
                          control1: point(0.075, 0.55 + wave), control2: point(0.16, 0.58))
            path.closeSubpath()
        }
    }

    private var sprite: some View {
        Image(character.assetName)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
    }

    private func point(_ horizontal: CGFloat, _ vertical: CGFloat) -> CGPoint {
        CGPoint(x: horizontal * size, y: vertical * size)
    }
}

#Preview("Три персонажа записи") {
    HStack(spacing: 24) {
        ForEach(RecordingMascotCharacter.allCases, id: \.self) { character in
            VStack {
                RecordingMascotCharacterView(character: character, size: 64)
                Text(character.title)
            }
        }
    }
    .padding(20)
}
