//
//  ModelCatalogueTests.swift
//  KekosoTests
//

import FluidAudio
import Foundation
import Testing
@testable import Kekoso

/// Тесты стартового каталога из пяти моделей (Task 5, `models-library`): уникальность
/// идентификаторов, обязательные продуктовые поля и честная деградация к «not measured»
/// вместо выдуманной шкалы (R5) у моделей без снятого замера.
@Suite("Каталог моделей (ModelCatalogue)")
struct ModelCatalogueTests {
    @Test("каталог содержит ровно пять моделей")
    func catalogueHasFiveModels() {
        #expect(ModelCatalogue.all.count == 5)
    }

    @Test("идентификаторы моделей уникальны")
    func identifiersAreUnique() {
        let identifiers = ModelCatalogue.all.map(\.identifier)

        #expect(Set(identifiers).count == identifiers.count)
    }

    @Test("у каждой модели заполнены вендор, лицензия и число языков")
    func everyModelHasVendorLicenseAndLanguageCount() {
        for descriptor in ModelCatalogue.all {
            #expect(!descriptor.vendor.name.isEmpty, "\(descriptor.identifier) без вендора")
            #expect(!descriptor.license.name.isEmpty, "\(descriptor.identifier) без лицензии")
            #expect(descriptor.languageCount > 0, "\(descriptor.identifier) без числа языков")
        }
    }

    @Test("Whisper-модели предупреждают о додумывании текста")
    func whisperModelsHaveCaution() {
        let whisperModels = ModelCatalogue.all.filter {
            if case .whisper = $0.family { return true }
            return false
        }

        #expect(whisperModels.count == 2)
        for descriptor in whisperModels {
            #expect(descriptor.caution?.isEmpty == false, "\(descriptor.identifier) без caution")
        }
    }

    /// Вендор SenseVoice обещает «50+ языков», но словарь модели (25 055 токенов) не содержит
    /// ни одного кириллического символа — русская речь выходит транслитерацией на латинице.
    /// Каталог обязан сказать об этом до установки: перечислением языков вместо числа вендора
    /// и предупреждением (R17). Тест держит обе половины этого обещания.
    @Test("SenseVoice перечисляет свои пять языков и предупреждает об отсутствии кириллицы")
    func senseVoiceDeclaresItsRealLanguages() {
        let descriptor = ModelDescriptor.senseVoiceSmallInt8

        #expect(descriptor.languageCount == 5)
        #expect(descriptor.languageNote?.contains("Chinese") == true)
        #expect(descriptor.languageNote?.contains("50") != true, "число вендора вернулось в карточку")
        #expect(descriptor.caution?.contains("Cyrillic") == true)
    }

    /// Замеры сняты для всего каталога: WER — из публикаций, названных в `source`, RTFx трёх
    /// последних моделей — на нашем железе (`docs/benchmarks/model-speed.md`, поэтому у них
    /// `source == nil`). Требование R5 никуда не делось и проверяется там, где ему место —
    /// в `ModelScoreLogic`: метрика `nil` по-прежнему даёт «not measured» и ноль точек.
    @Test("каждая запись каталога несёт и качество, и скорость")
    func everyCatalogueEntryCarriesBothMetrics() {
        for descriptor in ModelCatalogue.all {
            #expect(descriptor.quality != nil, "\(descriptor.identifier) без качества")
            #expect(descriptor.speed != nil, "\(descriptor.identifier) без скорости")
        }
    }

    /// Собственный замер обязан быть отличим от вендорского: у числа, снятого нами, источника
    /// нет и быть не может, а у процитированного — обязан быть, иначе через полгода не понять,
    /// откуда взялась цифра.
    @Test("качество каталога всегда со ссылкой на публикацию")
    func qualityMetricsAlwaysCiteASource() {
        for descriptor in ModelCatalogue.all {
            #expect(descriptor.quality?.source != nil, "\(descriptor.identifier): качество без источника")
        }
    }

    /// Карточки стоят друг под другом, и точки в колонках читаются как рейтинг. Значит числа
    /// обязаны быть получены одной меркой — иначе сравнение врёт: 96.5× на M2 и 19.3× на
    /// M4 Max говорят о разном железе, а не о разных моделях, а WER на FLEURS ru и на
    /// LibriSpeech test-clean — о разных испытаниях. Именно это и было в каталоге до сведения
    /// всех замеров к одной мерке.
    @Test("качество всего каталога измерено одним испытанием — LibriSpeech test-clean")
    func qualityIsMeasuredOnTheSameBenchmark() {
        for descriptor in ModelCatalogue.all {
            let context = descriptor.quality?.context ?? ""
            #expect(
                context.hasPrefix("LibriSpeech test-clean"),
                "\(descriptor.identifier): качество измерено на «\(context)», а не на общем испытании"
            )
        }
    }

    @Test("скорость всего каталога снята на одной машине — нашей")
    func speedIsMeasuredOnTheSameMachine() {
        for descriptor in ModelCatalogue.all {
            #expect(
                descriptor.speed?.context == "M4 Max",
                "\(descriptor.identifier): скорость снята на «\(descriptor.speed?.context ?? "—")»"
            )
            #expect(
                descriptor.speed?.source == nil,
                "\(descriptor.identifier): у собственного замера скорости не может быть публикации"
            )
        }
    }

    @Test("Parakeet-модели каталога несут измеренные метрики с источником")
    func parakeetModelsCarryMeasuredMetrics() {
        #expect(ModelDescriptor.parakeetTDTv3Int8Catalogued.quality != nil)
        #expect(ModelDescriptor.parakeetTDTv3Int8Catalogued.speed != nil)
        #expect(ModelDescriptor.parakeetTdtCtc110m.quality != nil)
        #expect(ModelDescriptor.parakeetTdtCtc110m.speed != nil)
    }

    @Test("directoryName моделей FluidInference совпадает с folderName их Repo")
    func directoryNameMatchesFluidAudioRepoFolderName() {
        #expect(ModelDescriptor.parakeetTDTv3Int8Catalogued.directoryName == Repo.parakeetV3.folderName)
        #expect(ModelDescriptor.parakeetTdtCtc110m.directoryName == Repo.parakeetTdtCtc110m.folderName)
        #expect(ModelDescriptor.senseVoiceSmallInt8.directoryName == Repo.senseVoiceSmall.folderName)
    }

    @Test("модель по умолчанию остаётся Parakeet v3 — онбординг не меняется")
    func defaultModelStaysParakeetV3() {
        #expect(ModelCatalogue.defaultModel.identifier == ModelDescriptor.parakeetTDTv3Int8.identifier)
        #expect(ModelCatalogue.defaultModel.identifier == ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier)
    }

    // MARK: - Выбор языка (Models library)

    @Test("выбор языка предлагается только там, где подсказка что-то меняет")
    func languageSelectionOfferedOnlyWhereItMatters() {
        let selectable = ModelCatalogue.all
            .filter { !$0.selectableLanguages.isEmpty }
            .map(\.identifier)

        // Обе Whisper и Parakeet v3 — да. Одноязычная Parakeet TDT-CTC 110M и SenseVoice, чей
        // движок параметра языка не имеет вовсе, — нет.
        #expect(Set(selectable) == Set([
            "parakeet-tdt-0.6b-v3-int8",
            "whisper-large-v3-turbo-632mb",
            "whisper-small-216mb"
        ]))
    }

    @Test("предлагаемые языки — из каталога языков, без выдуманных кодов")
    func selectableLanguagesAreCatalogued() {
        for descriptor in ModelCatalogue.all {
            for language in descriptor.selectableLanguages {
                #expect(ASRLanguageCatalogue.entry(for: language) != nil)
            }
        }
    }

    @Test("число языков в карточке не расходится с числом предлагаемых на выбор")
    func languageCountMatchesSelectableLanguages() {
        for descriptor in ModelCatalogue.all where !descriptor.selectableLanguages.isEmpty {
            #expect(descriptor.selectableLanguages.count == descriptor.languageCount)
        }
    }
}
