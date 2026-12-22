//
//  KeychainAPIKeyStoreTests.swift
//  KekosoTests
//

import Foundation
import Security
import Testing
@testable import Kekoso

/// Фейковый мост к Security.framework в памяти — тесты не должны трогать реальный Keychain
/// (реальные вызовы в CI зависают или падают `errSecInteractionNotAllowed`). Хранит последний
/// собранный словарь `add`, чтобы тесты могли проверить его содержимое напрямую — именно так
/// проверяется отсутствие ключа в атрибутах запроса (AC3). Образец — `FakeSecurityKeychainBacking`
/// из `LicenseStoreTests`.
private nonisolated final class FakeSecurityKeychainBacking: SecurityKeychainBacking, @unchecked Sendable {
    private(set) var addedQueries: [[String: Any]] = []
    private(set) var deleteCallCount = 0
    private var storedData: Data?
    var stubbedCopyStatus: OSStatus?
    var stubbedAddStatus: OSStatus?
    var stubbedDeleteStatus: OSStatus?

    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?) {
        if let stubbedCopyStatus {
            return (stubbedCopyStatus, nil)
        }
        guard let storedData else {
            return (errSecItemNotFound, nil)
        }
        return (errSecSuccess, storedData as AnyObject)
    }

    func add(_ query: [String: Any]) -> OSStatus {
        addedQueries.append(query)
        if let stubbedAddStatus {
            return stubbedAddStatus
        }
        storedData = query[kSecValueData as String] as? Data
        return errSecSuccess
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        deleteCallCount += 1
        if let stubbedDeleteStatus {
            return stubbedDeleteStatus
        }
        let hadData = storedData != nil
        storedData = nil
        return hadData ? errSecSuccess : errSecItemNotFound
    }
}

@Suite("Хранилище ключа OpenRouter (KeychainAPIKeyStore)")
struct KeychainAPIKeyStoreTests {
    // MARK: - Round-trip

    @Test("read возвращает nil, пока ключ ещё не записан")
    func readIsNilBeforeWrite() throws {
        let store = KeychainAPIKeyStore(backend: FakeSecurityKeychainBacking())

        #expect(try store.read() == nil)
    }

    @Test("write затем read отдают тот же ключ")
    func writeThenReadRoundTrips() throws {
        let store = KeychainAPIKeyStore(backend: FakeSecurityKeychainBacking())

        try store.write("sk-or-v1-abc123")

        #expect(try store.read() == "sk-or-v1-abc123")
    }

    @Test("повторный write замещает существующую запись, а не добавляет вторую")
    func writeReplacesExistingRecord() throws {
        let backend = FakeSecurityKeychainBacking()
        let store = KeychainAPIKeyStore(backend: backend)

        try store.write("sk-or-v1-first")
        try store.write("sk-or-v1-second")

        #expect(try store.read() == "sk-or-v1-second")
        #expect(backend.deleteCallCount == 2)
        #expect(backend.addedQueries.count == 2)
    }

    @Test("delete удаляет запись — read после delete снова возвращает nil")
    func deleteRemovesRecord() throws {
        let store = KeychainAPIKeyStore(backend: FakeSecurityKeychainBacking())
        try store.write("sk-or-v1-abc123")

        try store.delete()

        #expect(try store.read() == nil)
    }

    @Test("delete на пустом хранилище не бросает (errSecItemNotFound — не ошибка)")
    func deleteOnEmptyStoreDoesNotThrow() throws {
        let store = KeychainAPIKeyStore(backend: FakeSecurityKeychainBacking())

        try store.delete()
    }

    // MARK: - Атрибуты запроса не содержат ключ (AC3)

    /// [DEC-010]: ключ обязан жить только в зашифрованном значении, не в атрибутах запроса —
    /// `security dump-keychain` отдаёт атрибуты без пароля, поэтому проверка отсутствия ключа
    /// вне `kSecValueData` защищает от регрессии, при которой секрет случайно попал бы в
    /// `kSecAttrAccount`/`kSecAttrService` или другой видимый атрибут.
    @Test("write: ключ лежит только в kSecValueData, в остальных атрибутах его нет")
    func writeStoresKeyOnlyInValueData() throws {
        let backend = FakeSecurityKeychainBacking()
        let store = KeychainAPIKeyStore(backend: backend)
        let key = "sk-or-v1-SECR3T0000VALUEXXXXX"

        try store.write(key)

        let addedQuery = try #require(backend.addedQueries.last)
        for (attributeKey, value) in addedQuery where attributeKey != kSecValueData as String {
            let stringValue = String(describing: value)
            #expect(!stringValue.contains(key), "атрибут \(attributeKey) содержит ключ")
        }
        let payload = try #require(addedQuery[kSecValueData as String] as? Data)
        #expect(String(data: payload, encoding: .utf8) == key)
    }

    // MARK: - Проброс кодов ошибок Security.framework

    @Test("read: неожиданный статус Security.framework даёт unhandledStatus")
    func readPropagatesUnhandledStatus() throws {
        let backend = FakeSecurityKeychainBacking()
        backend.stubbedCopyStatus = errSecAuthFailed
        let store = KeychainAPIKeyStore(backend: backend)

        #expect(throws: APIKeyStoreError.unhandledStatus(errSecAuthFailed)) {
            try store.read()
        }
    }

    @Test("write: неожиданный статус Security.framework при добавлении даёт unhandledStatus")
    func writePropagatesUnhandledStatus() throws {
        let backend = FakeSecurityKeychainBacking()
        backend.stubbedAddStatus = errSecAuthFailed
        let store = KeychainAPIKeyStore(backend: backend)

        #expect(throws: APIKeyStoreError.unhandledStatus(errSecAuthFailed)) {
            try store.write("sk-or-v1-abc123")
        }
    }

    @Test("delete: неожиданный статус Security.framework даёт unhandledStatus")
    func deletePropagatesUnhandledStatus() throws {
        let backend = FakeSecurityKeychainBacking()
        backend.stubbedDeleteStatus = errSecAuthFailed
        let store = KeychainAPIKeyStore(backend: backend)

        #expect(throws: APIKeyStoreError.unhandledStatus(errSecAuthFailed)) {
            try store.delete()
        }
    }

    // MARK: - MemoryAPIKeyStore

    @Test("MemoryAPIKeyStore: write затем read отдают тот же ключ, delete очищает")
    func memoryStoreRoundTrips() throws {
        let store = MemoryAPIKeyStore()

        #expect(try store.read() == nil)

        try store.write("sk-or-v1-memory")
        #expect(try store.read() == "sk-or-v1-memory")

        try store.delete()
        #expect(try store.read() == nil)
    }

    // MARK: - readState (REV-42) — единая классификация для трёх потребителей

    @Test("readState: пустое хранилище — .absent")
    func readStateEmptyStoreIsAbsent() {
        let store = MemoryAPIKeyStore()
        #expect(store.readState() == .absent)
    }

    @Test("readState: сохранённый непустой ключ — .present с самой строкой")
    func readStatePresentCarriesKey() throws {
        let store = MemoryAPIKeyStore(storedKey: "sk-or-v1-abc")
        #expect(store.readState() == .present("sk-or-v1-abc"))
    }

    @Test("readState: пустая строка в хранилище — .absent, не .present")
    func readStateEmptyStringIsAbsent() throws {
        let store = MemoryAPIKeyStore(storedKey: "")
        #expect(store.readState() == .absent)
    }

    @Test("readState: read() бросает — .unreadable, не .absent")
    func readStateThrowingStoreIsUnreadable() {
        let store = ThrowingAPIKeyStore()
        #expect(store.readState() == .unreadable)
    }
}
