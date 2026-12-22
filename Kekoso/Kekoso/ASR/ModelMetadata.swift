//
//  ModelMetadata.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Семейство (движок) модели распознавания речи — определяет, какой из трёх установщиков
/// (`AsrModels.download`, `ModelHub.download`, `WhisperKit.download`) обслуживает модель.
///
/// `Equatable` написан руками: `AsrModelVersion` в FluidAudio 0.15.5 объявлен без `Equatable`,
/// автосинтез не сработал бы и утащил бы за собой `ModelDescriptor: Equatable`.
nonisolated enum ModelFamily: Sendable, Equatable {
    case parakeet(AsrModelVersion)
    case senseVoice
    case whisper(variant: String)

    static func == (lhs: ModelFamily, rhs: ModelFamily) -> Bool {
        switch (lhs, rhs) {
        case (.parakeet(let left), .parakeet(let right)):
            return left.stableIdentifier == right.stableIdentifier
        case (.senseVoice, .senseVoice):
            return true
        case (.whisper(let left), .whisper(let right)):
            return left == right
        default:
            return false
        }
    }
}

/// Стабильное строковое представление `AsrModelVersion` — сам тип из FluidAudio не даёт
/// сравнить свои кейсы напрямую (нет `Equatable`), а сравнивать по этому представлению
/// надёжнее, чем полагаться на будущее появление `rawValue`/`Equatable` в пакете.
nonisolated private extension AsrModelVersion {
    var stableIdentifier: String {
        switch self {
        case .v2: return "v2"
        case .v3: return "v3"
        case .tdtCtc110m: return "tdtCtc110m"
        case .tdtJa: return "tdtJa"
        }
    }
}

/// Вендор (автор весов) модели — логотип и его запасной вариант для карточки в Models library.
nonisolated struct ModelVendor: Sendable, Equatable {
    /// Отображаемое имя, например «NVIDIA».
    let name: String

    /// Имя ассета в `Assets.xcassets`, например «VendorNVIDIA».
    let logoAssetName: String

    /// SF Symbol на случай, если векторный ассет вендора отсутствует в бандле.
    let fallbackSymbol: String
}

/// Лицензия весов модели — имя и ссылка на полный текст, показывается в карточке и в About (R15).
nonisolated struct ModelLicense: Sendable, Equatable {
    /// Например, «CC BY 4.0».
    let name: String
    let url: URL
}

/// Измеренная величина (WER % или RTFx) с контекстом замера.
///
/// `source` не имеет значения по умолчанию — модель без снятого замера не создаёт `ModelMetric`
/// вовсе (использует `nil`), а не публикует число без источника (R5).
nonisolated struct ModelMetric: Sendable, Equatable {
    let value: Double
    /// Датасет/железо замера, например «FLEURS ru» или «M4 Pro».
    let context: String

    /// Публикация, из которой взято число, — `nil` у замеров, снятых нами самими: выдуманная
    /// ссылка была бы хуже её отсутствия. Методика собственных прогонов описана в
    /// `docs/benchmarks/model-speed.md`; в интерфейс `source` не выводится (карточка показывает
    /// только число и контекст), он существует ради прослеживаемости цифры в коде.
    let source: URL?

    init(value: Double, context: String, source: URL? = nil) {
        self.value = value
        self.context = context
        self.source = source
    }
}
