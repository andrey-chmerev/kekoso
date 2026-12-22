import Foundation
import Testing
@testable import Kekoso

@Suite("Обновления и регистрация ссылок в собранном приложении")
struct URLSchemeRegistrationTests {
    @Test("После удаления активации приложение не перехватывает старые ссылки оплаты")
    func noActivationScheme() {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(!schemes.contains { $0.lowercased() == "kekoso" })
    }

    @Test("Обновления проверяются автоматически из рабочего канала без пакетов установщика")
    func updateSettings() {
        let info = Bundle.main.infoDictionary
        #expect(info?["SUEnableAutomaticChecks"] as? Bool == true)
        #expect(info?["SUFeedURL"] as? String == "https://updates.kekoso.app/appcast.xml")
        #expect(info?["SUAllowsPackageUpdates"] as? Bool == false)
        let key = info?["SUPublicEDKey"] as? String ?? ""
        #expect(Data(base64Encoded: key)?.count == 32)
    }
}
