//
//  ModelMetadataTests.swift
//  KekosoTests
//

import FluidAudio
import Foundation
import Testing

@testable import Kekoso

/// Тесты продуктовых полей дескриптора модели (Task 1, `models-library`): ручное сравнение
/// `ModelFamily` (у `AsrModelVersion` из FluidAudio нет `Equatable`) и `Equatable` по новым
/// полям `ModelDescriptor`.
@Suite("Метаданные модели (ModelFamily, ModelDescriptor)")
struct ModelMetadataTests {
    // MARK: - ModelFamily

    @Test("одна и та же версия Parakeet равна сама себе")
    func parakeetSameVersionIsEqual() {
        #expect(ModelFamily.parakeet(.v3) == ModelFamily.parakeet(.v3))
    }

    @Test("разные версии Parakeet не равны")
    func parakeetDifferentVersionsAreNotEqual() {
        #expect(ModelFamily.parakeet(.v3) != ModelFamily.parakeet(.tdtCtc110m))
    }

    @Test("senseVoice равен сам себе")
    func senseVoiceIsEqual() {
        #expect(ModelFamily.senseVoice == ModelFamily.senseVoice)
    }

    @Test("Whisper с одним и тем же вариантом равен сам себе")
    func whisperSameVariantIsEqual() {
        #expect(ModelFamily.whisper(variant: "large-v3-turbo") == ModelFamily.whisper(variant: "large-v3-turbo"))
    }

    @Test("Whisper с разными вариантами не равны")
    func whisperDifferentVariantsAreNotEqual() {
        #expect(ModelFamily.whisper(variant: "a") != ModelFamily.whisper(variant: "b"))
    }

    @Test("разные семейства не равны между собой")
    func differentFamiliesAreNotEqual() {
        #expect(ModelFamily.parakeet(.v3) != ModelFamily.senseVoice)
        #expect(ModelFamily.senseVoice != ModelFamily.whisper(variant: "small"))
        #expect(ModelFamily.whisper(variant: "small") != ModelFamily.parakeet(.v3))
    }

    // MARK: - ModelDescriptor: Equatable по новым полям

    /// Базовый дескриптор для сравнения "всё одинаково, кроме одного поля" — по одному тесту
    /// на новое поле, чтобы поймать регресс синтезированного `Equatable`.
    private func makeDescriptor(
        family: ModelFamily = .parakeet(.v3),
        vendor: ModelVendor = ModelVendor(name: "NVIDIA", logoAssetName: "VendorNVIDIA", fallbackSymbol: "cpu"),
        license: ModelLicense = ModelLicense(name: "CC BY 4.0", url: URL(string: "https://example.com/license")!),
        languageCount: Int = 25,
        languageNote: String? = nil,
        quality: ModelMetric? = ModelMetric(value: 7.2, context: "FLEURS ru", source: URL(string: "https://example.com/wer")!),
        speed: ModelMetric? = ModelMetric(value: 210, context: "M4 Pro", source: URL(string: "https://example.com/rtfx")!),
        caution: String? = nil
    ) -> ModelDescriptor {
        ModelDescriptor(
            identifier: "test-model",
            displayName: "Test Model",
            directoryName: "test-model",
            repoRemotePath: "owner/test-model",
            componentPaths: ["file.bin"],
            approximateTotalSizeBytes: 100,
            family: family,
            vendor: vendor,
            license: license,
            languageCount: languageCount,
            languageNote: languageNote,
            quality: quality,
            speed: speed,
            caution: caution
        )
    }

    @Test("дескрипторы с одинаковыми новыми полями равны")
    func descriptorsWithSameFieldsAreEqual() {
        #expect(makeDescriptor() == makeDescriptor())
    }

    @Test("разное семейство делает дескрипторы неравными")
    func differentFamilyMakesDescriptorsUnequal() {
        #expect(makeDescriptor(family: .parakeet(.v3)) != makeDescriptor(family: .senseVoice))
    }

    @Test("разный вендор делает дескрипторы неравными")
    func differentVendorMakesDescriptorsUnequal() {
        let other = ModelVendor(name: "Alibaba", logoAssetName: "VendorAlibaba", fallbackSymbol: "cpu")
        #expect(makeDescriptor() != makeDescriptor(vendor: other))
    }

    @Test("разная лицензия делает дескрипторы неравными")
    func differentLicenseMakesDescriptorsUnequal() {
        let other = ModelLicense(name: "Apache 2.0", url: URL(string: "https://example.com/apache")!)
        #expect(makeDescriptor() != makeDescriptor(license: other))
    }

    @Test("разное число языков делает дескрипторы неравными")
    func differentLanguageCountMakesDescriptorsUnequal() {
        #expect(makeDescriptor(languageCount: 25) != makeDescriptor(languageCount: 1))
    }

    @Test("разная пометка к числу языков делает дескрипторы неравными")
    func differentLanguageNoteMakesDescriptorsUnequal() {
        #expect(makeDescriptor(languageNote: nil) != makeDescriptor(languageNote: "в основном английский"))
    }

    @Test("разная метрика качества делает дескрипторы неравными")
    func differentQualityMakesDescriptorsUnequal() {
        let other = ModelMetric(value: 18, context: "FLEURS ru", source: URL(string: "https://example.com/wer")!)
        #expect(makeDescriptor() != makeDescriptor(quality: other))
    }

    @Test("отсутствие замера качества делает дескрипторы неравными")
    func missingQualityMakesDescriptorsUnequal() {
        #expect(makeDescriptor(quality: nil) != makeDescriptor())
    }

    @Test("разная метрика скорости делает дескрипторы неравными")
    func differentSpeedMakesDescriptorsUnequal() {
        let other = ModelMetric(value: 5, context: "M4 Pro", source: URL(string: "https://example.com/rtfx")!)
        #expect(makeDescriptor() != makeDescriptor(speed: other))
    }

    @Test("разное предупреждение делает дескрипторы неравными")
    func differentCautionMakesDescriptorsUnequal() {
        #expect(makeDescriptor(caution: nil) != makeDescriptor(caution: "склонен додумывать текст"))
    }

    @Test("существующие места конструирования без новых полей используют дефолты")
    func legacyConstructionSiteUsesDefaults() {
        let legacy = ModelDescriptor(
            identifier: "legacy",
            displayName: "Legacy Model",
            directoryName: "legacy",
            repoRemotePath: "owner/legacy",
            componentPaths: [],
            approximateTotalSizeBytes: 42
        )

        #expect(legacy.family == .parakeet(.v3))
        #expect(legacy.languageCount == 0)
        #expect(legacy.languageNote == nil)
        #expect(legacy.quality == nil)
        #expect(legacy.speed == nil)
        #expect(legacy.caution == nil)
    }
}
