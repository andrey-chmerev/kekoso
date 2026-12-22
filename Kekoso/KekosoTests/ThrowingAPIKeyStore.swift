//
//  ThrowingAPIKeyStore.swift
//  KekosoTests
//

import Foundation
@testable import Kekoso

/// Хранилище ключа, которое всегда бросает на чтении — `MemoryAPIKeyStore` синтетического
/// прогона такого не умеет вовсе, а «ключа нет» от «Keychain не читается» (REV-24, REV-37,
/// REV-42) иначе не различить без живого сбоя Security.framework. Общий для сьютов
/// `AppEnvironmentTranslationTests`, `KeychainAPIKeyStoreTests` и `OpenRouterTranslatorTests`
/// (TEST-1, раунд 4) — три частные копии одного и того же расходились бы на первой правке протокола.
nonisolated struct ThrowingAPIKeyStore: APIKeyStoring {
    struct ReadFailure: Error {}

    func read() throws -> String? { throw ReadFailure() }
    func write(_ key: String) throws {}
    func delete() throws {}
}
