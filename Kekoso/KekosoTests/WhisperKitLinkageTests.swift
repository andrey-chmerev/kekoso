//
//  WhisperKitLinkageTests.swift
//  KekosoTests
//

import Foundation
import Testing

@testable import Kekoso

/// Тест-«дымок» на вторую внешнюю зависимость проекта.
///
/// `project.pbxproj` правится руками (Xcode-проект не генерируется), и ошибка в секциях
/// `XCRemoteSwiftPackageReference`/`XCSwiftPackageProductDependency` ломает не сборку, а
/// линковку продукта с таргетом — проект открывается, зависимость разрешается, а типов
/// пакета у приложения нет. Этот тест закрывает именно такой исход.
///
/// Проверка идёт через `WhisperKitAvailability` в таргете приложения, а не прямым
/// `import WhisperKit`: у `KekosoTests` нет собственной SPM-зависимости
/// (`packageProductDependencies = ()`), и прямой импорт проверял бы другое свойство сборки.
@Suite("Линковка WhisperKit с таргетом приложения")
struct WhisperKitLinkageTests {
    @Test("приложение видит типы WhisperKit — продукт слинкован, а не только разрешён")
    func whisperKitTypesAreAvailableToTheApp() {
        #expect(WhisperKitAvailability.knownModelVariantCount > 0)
    }

    @Test("перечисление вариантов моделей непустое и содержит крупные варианты каталога")
    func knownVariantsCoverCatalogueFamilies() {
        let names = WhisperKitAvailability.knownModelVariantNames

        #expect(names.isEmpty == false)
        #expect(names.contains { $0.lowercased().contains("large") })
        #expect(names.contains { $0.lowercased().contains("small") })
    }
}
