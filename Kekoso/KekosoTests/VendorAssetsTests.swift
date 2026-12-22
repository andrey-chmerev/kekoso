//
//  VendorAssetsTests.swift
//  KekosoTests
//

import AppKit
import Testing
@testable import Kekoso

/// Логотипы вендоров в карточках Models library (Task 15, R16): для каждого вендора каталога
/// либо в бандле есть векторный ассет `vendor.logoAssetName`, либо задан непустой `fallbackSymbol`
/// (SF Symbol) — карточка никогда не остаётся совсем без опознавательного знака.
///
/// Моно-SVG (`VendorNVIDIA`, `VendorOpenAI`, `VendorAlibaba`) взяты из `@lobehub/icons-static-svg`
/// версии 1.94.0 (MIT-лицензия пакета) — покрывает сам SVG-файл, но не товарные знаки вендоров.
/// Использование здесь номинативное: обозначить автора весов конкретной модели в карточке
/// каталога, а не в маркетинге продукта.
@Suite("Логотипы вендоров в бандле (VendorAssets)")
struct VendorAssetsTests {
    @Test("у каждого вендора каталога есть ассет в бандле или непустой fallbackSymbol")
    func everyVendorResolvesAssetOrHasFallback() {
        for descriptor in ModelCatalogue.all {
            let vendor = descriptor.vendor
            let hasAsset = NSImage(named: vendor.logoAssetName) != nil
            let hasFallback = !vendor.fallbackSymbol.isEmpty

            #expect(
                hasAsset || hasFallback,
                """
                \(descriptor.identifier): вендор «\(vendor.name)» без ассета \
                «\(vendor.logoAssetName)» и без fallbackSymbol
                """
            )
        }
    }
}
