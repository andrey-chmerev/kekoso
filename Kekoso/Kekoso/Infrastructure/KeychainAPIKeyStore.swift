//
//  KeychainAPIKeyStore.swift
//  Kekoso
//

import Foundation
import os
import Security

/// Ошибки хранилища ключа OpenRouter.
nonisolated enum APIKeyStoreError: Error, Equatable {
    /// Security.framework вернул код ошибки, отличный от `errSecSuccess` / `errSecItemNotFound`.
    case unhandledStatus(OSStatus)

    /// Запись в Keychain найдена, но не удалось разобрать из неё UTF-8 строку (повреждённая
    /// запись — не повод падать, только сигнал попросить ключ заново).
    case invalidStoredData
}

/// Протокол доступа к ключу OpenRouter позволяет подменить хранилище в тестах, поэтому
/// конвейер перевода не завязывается на Keychain напрямую и тестируется без обращения
/// к реальному Security.framework.
nonisolated protocol APIKeyStoring: Sendable {
    /// Сохранённый ключ или `nil`, если пользователь его ещё не ввёл.
    func read() throws -> String?

    /// Сохраняет ключ, замещая существующую запись при её наличии.
    func write(_ key: String) throws

    /// Удаляет запись о ключе, если она есть.
    func delete() throws
}

/// Что лежит в хранилище ключа OpenRouter, увиденное сквозь единственную классификацию
/// «пусто / есть / не читается» (REV-42) — до этого типа три места (`AppEnvironment
/// .translationReadiness()`, `AppEnvironment.keyPresence(from:)`, `IntegrationsViewLogic
/// .initialStatus`) сами решали, чем пустая строка отличается от отсутствия ключа и от ошибки
/// чтения, и с каждой правкой рисковали разойтись в этом решении.
nonisolated enum StoredKeyState: Equatable {
    /// Ключ есть и непуст — сама строка нужна вызывающей стороне (например, чтобы отдать её
    /// в `OpenRouterModelCatalogStore.load(apiKey:)`), поэтому несётся вместе со случаем,
    /// а не проверяется отдельным `read()` следом.
    case present(String)

    /// Записи нет, либо она есть, но пуста — пустая строка равносильна отсутствию ключа
    /// (человек не мог сохранить пустой ключ через `IntegrationsView`, поэтому пустая запись
    /// возможна только как переходное состояние, которое не стоит выдавать за настоящий ключ).
    case absent

    /// `read()` бросил ошибку — Keychain не ответил, а не «ключа нет» (REV-8, REV-24, REV-25):
    /// разные тексты и разное продолжение для человека, поэтому разные случаи, а не общий `nil`.
    case unreadable
}

nonisolated extension APIKeyStoring {
    /// Единая точка чтения и классификации ключа (REV-42) — три потребителя выше отображают
    /// её в свои собственные типы (`TranslationReadiness`, `TranslationViewLogic.KeyPresence`,
    /// `IntegrationsViewLogic.StoredKeyStatus`), но сама классификация решается один раз здесь.
    /// Ошибка логируется без текста ключа и без деталей запроса — только факт и тип ошибки,
    /// тем же правилом, что и остальной аудит `logger.*` в контуре перевода (R22).
    func readState() -> StoredKeyState {
        do {
            guard let stored = try read(), !stored.isEmpty else {
                return .absent
            }
            return .present(stored)
        } catch {
            Logger(subsystem: "app.kekoso.Kekoso", category: "translation").error("""
                stored key state not read: OpenRouter key store failed: \
                \(String(describing: error), privacy: .public)
                """)
            return .unreadable
        }
    }
}

/// Хранилище ключа OpenRouter на нативном Security.framework.
///
/// Атрибуты записи: `kSecClassGenericPassword`, service `app.kekoso.Kekoso` (константа, а не
/// `Bundle.main.bundleIdentifier` — у отладочной сборки свой bundle id `app.kekoso.Kekoso.debug`,
/// а Keychain общий; см. CLAUDE.md, [DEC-010]), account `"openRouterAPIKey"`,
/// `kSecAttrAccessibleAfterFirstUnlock`. `kSecAttrSynchronizable` и
/// `kSecUseDataProtectionKeychain` не задаются: второй без keychain access group из
/// provisioning profile отдаёт `errSecMissingEntitlement` ([DEC-010], research.md Pitfall 23).
/// Значение — сам ключ UTF-8 целиком в `kSecValueData`; в атрибуты запроса ключ не попадает —
/// `security dump-keychain` отдаёт атрибуты без пароля, поэтому секрет обязан жить только
/// в зашифрованном значении.
nonisolated struct KeychainAPIKeyStore: APIKeyStoring {
    private static let service = "app.kekoso.Kekoso"
    private let account: String

    /// `Sendable`-обёртка требуется протоколом `APIKeyStoring` (переводчик читает ключ из
    /// фоновой задачи). Этого же требуем от системного моста.
    /// Системный мост — структура без
    /// состояния, фейк в тестах объявляет `@unchecked Sendable` под своим замком.
    private let backend: any SecurityKeychainBacking & Sendable

    /// В продакшене — `SystemSecurityKeychainBacking()`, в тестах — фейк, реализующий
    /// `SecurityKeychainBacking` и хранящий данные в памяти.
    init(backend: any SecurityKeychainBacking & Sendable = SystemSecurityKeychainBacking(),
         account: String = "openRouterAPIKey") {
        self.account = account
        self.backend = backend
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account
        ]
    }

    func read() throws -> String? {
        var searchQuery = query
        searchQuery[kSecReturnData as String] = true
        searchQuery[kSecMatchLimit as String] = kSecMatchLimitOne

        let (status, result) = backend.copyMatching(searchQuery)

        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw APIKeyStoreError.unhandledStatus(status)
        }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw APIKeyStoreError.invalidStoredData
        }
        return key
    }

    func write(_ key: String) throws {
        // Удаляем существующую запись, затем добавляем новую — write всегда ведёт себя как
        // "заместить существующую", а не как "добавить вторую".
        _ = backend.delete(query)

        var addQuery = query
        addQuery[kSecValueData as String] = Data(key.utf8)
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = backend.add(addQuery)
        guard status == errSecSuccess else {
            throw APIKeyStoreError.unhandledStatus(status)
        }
    }

    func delete() throws {
        let status = backend.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw APIKeyStoreError.unhandledStatus(status)
        }
    }
}

/// Хранилище ключа в памяти — для `isSyntheticRun` и превью, чтобы тесты и канва не трогали
/// живой Keychain. Форма `nonisolated final class … @unchecked Sendable` с `NSLock` продиктована
/// изоляцией, не вкусом: `APIKeyStoring` — нонизолированный протокол, а при
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` класс по умолчанию изолирован на главном акторе
/// и такое требование не удовлетворит. Образец — `VocabularyPostProcessor`.
nonisolated final class MemoryAPIKeyStore: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storedKey: String?

    init(storedKey: String? = nil) {
        self.storedKey = storedKey
    }

    func read() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storedKey
    }

    func write(_ key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storedKey = key
    }

    func delete() throws {
        lock.lock()
        defer { lock.unlock() }
        storedKey = nil
    }
}
