//
//  URLSchemeRegistrationTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// После оплаты браузер возвращает пользователя в приложение по ссылке
/// kekoso://activate?sale=... — без зарегистрированной URL-схемы возврат
/// не сработает вовсе. Тест проверяет не исходник Info.plist, а собранный
/// бандл: TEST_HOST у KekosoTests — приложение Kekoso, поэтому его бандл и есть
/// `Bundle.main` прогона.
///
/// Именно `Bundle.main`, а не поиск по идентификатору: у Debug-конфигурации свой
/// bundle id (`app.kekoso.Kekoso.debug`, см. `PRODUCT_BUNDLE_IDENTIFIER`), чтобы сборки
/// из Xcode не перебивали разрешения установленной копии, — и захардкоженный
/// идентификатор здесь проверял бы конфигурацию, а не Info.plist.
@Suite("Регистрация URL-схемы kekoso://")
struct URLSchemeRegistrationTests {
    @Test("Собранный бандл содержит CFBundleURLTypes со схемой kekoso")
    func bundleDeclaresKekosoScheme() throws {
        let hostBundle = Bundle.main

        let urlTypes = try #require(
            hostBundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        )

        let schemes = urlTypes.flatMap { entry -> [String] in
            entry["CFBundleURLSchemes"] as? [String] ?? []
        }

        #expect(schemes.contains("kekoso"))
    }

    @Test("Сгенерированные Xcode ключи не потерялись при добавлении INFOPLIST_FILE")
    func generatedKeysStillPresent() throws {
        let hostBundle = Bundle.main

        #expect(hostBundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true)
        #expect(
            (hostBundle.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String)?.isEmpty == false
        )
    }
}
