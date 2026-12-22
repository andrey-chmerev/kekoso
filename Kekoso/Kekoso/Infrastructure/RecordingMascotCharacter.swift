import Foundation

/// Стабильные значения хранятся в настройках; неизвестный будущий вариант заменяется пушистиком.
nonisolated enum RecordingMascotCharacter: String, CaseIterable, Sendable {
    case fluffy
    case octopus
    case gecko

    var title: String {
        switch self {
        case .fluffy: return Localized.text("Fluffy")
        case .octopus: return Localized.text("Octopus")
        case .gecko: return Localized.text("Gecko")
        }
    }

    var assetName: String {
        switch self {
        case .fluffy: return "RecordingFluffy"
        case .octopus: return "RecordingOctopus"
        case .gecko: return "RecordingGecko"
        }
    }

    var halfWalkDuration: TimeInterval {
        switch self {
        case .fluffy: return 2.8
        // Целое число циклов щупалец на проход: смена направления не меняет рисунок движения.
        case .octopus: return stepDuration * 3
        case .gecko: return 3.2
        }
    }

    var stepDuration: TimeInterval {
        switch self {
        case .fluffy: return 0.8
        case .octopus: return 1.4
        case .gecko: return 1.0
        }
    }

    /// Фаза одобренного пользователем обратного прохода осьминога.
    var stepPhaseOffset: TimeInterval { self == .octopus ? 0.8 : 0 }

    /// У осьминога сохраняется одобренный вид обратного прохода, независимо от движения.
    func mirrorsSprite(movingLeft: Bool) -> Bool {
        self == .octopus || movingLeft
    }
}
