import Foundation
import Security

/// Изолируем системные вызовы для проверки хранилища ключей провайдеров в памяти.
nonisolated protocol SecurityKeychainBacking {
    /// Соответствует `SecItemCopyMatching` — статус и найденные данные (обычно `Data` из
    /// `kSecReturnData`).
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?)

    /// Соответствует `SecItemAdd`.
    func add(_ query: [String: Any]) -> OSStatus

    /// Соответствует `SecItemDelete`.
    func delete(_ query: [String: Any]) -> OSStatus
}

/// Реальный мост к Security.framework — единственное место файла, которое трогает
/// `SecItem*` напрямую.
nonisolated struct SystemSecurityKeychainBacking: SecurityKeychainBacking {
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?) {
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    func add(_ query: [String: Any]) -> OSStatus {
        SecItemAdd(query as CFDictionary, nil)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}
