//
//  ModelDownloadScopeTests.swift
//  KekosoTests
//

import FluidAudio
import Foundation
import Testing
@testable import Kekoso

/// `ModelDownloadScope` — не тесты самой библиотеки FluidAudio, а тесты счётчика
/// вложенности и того, что флаг возвращается в прежнее значение (в том числе при
/// ошибке) — без единого реального сетевого запроса (см. Pitfall 1 в research.md).
///
/// Каждый тест целиком обёрнут в `GlobalOfflineModeGate.shared.withExclusiveAccess` —
/// `ModelHub.offlineMode` процессный и общий с тремя другими сьютами (`ASREngineTests`,
/// `MCPLibraryToolsTests`, `ModelStoreTests`), а Swift Testing по умолчанию гоняет тесты
/// параллельно; без сериализации утверждения ниже видят чужие изменения флага
/// (см. doc-комментарий `ModelDownloadScopeTestSupport.swift`).
@Suite("Управляемый офлайн-режим FluidAudio (ModelDownloadScope)")
struct ModelDownloadScopeTests {

    @Test("enableOfflineMode включает офлайн-режим FluidAudio")
    func enableOfflineModeSetsFlag() async {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.enableOfflineMode()

            #expect(ModelHub.offlineMode == true)
        }
    }

    @Test("allowingNetwork снимает офлайн-режим на время блока и возвращает его по завершении")
    func allowingNetworkRestoresFlagAfterSuccess() async throws {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.enableOfflineMode()

            var offlineInsideBlock = true
            await ModelDownloadScope.allowingNetwork {
                offlineInsideBlock = ModelHub.offlineMode
            }

            #expect(offlineInsideBlock == false)
            #expect(ModelHub.offlineMode == true)
        }
    }

    @Test("allowingNetwork возвращает офлайн-режим, даже если блок бросил ошибку")
    func allowingNetworkRestoresFlagAfterThrow() async {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.enableOfflineMode()

            struct DownloadFailure: Error {}

            await #expect(throws: DownloadFailure.self) {
                try await ModelDownloadScope.allowingNetwork {
                    throw DownloadFailure()
                }
            }

            #expect(ModelHub.offlineMode == true)
        }
    }

    @Test("вложенные allowingNetwork снимают офлайн один раз и возвращают его только на выходе из внешнего")
    func nestedAllowingNetworkRestoresOnlyOnOutermostExit() async throws {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.enableOfflineMode()

            await ModelDownloadScope.allowingNetwork {
                #expect(ModelHub.offlineMode == false)

                await ModelDownloadScope.allowingNetwork {
                    #expect(ModelHub.offlineMode == false)
                }

                // Внутренний блок завершился — внешний ещё выполняется, офлайн не должен
                // вернуться раньше срока.
                #expect(ModelHub.offlineMode == false)
            }

            #expect(ModelHub.offlineMode == true)
        }
    }

    /// Регресс на Pitfall 1 «через другую дверь»: `enableOfflineMode()` зовётся не только на
    /// старте, но и из `FluidAudioASREngine.init` при каждом переключении активной модели —
    /// то есть в том числе посреди чужой загрузки.
    @Test("конструирование движка посреди загрузки не закрывает открытое окно сети")
    func enableOfflineModeDoesNotCloseAnOpenNetworkWindow() async throws {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.resetForTesting()

            await ModelDownloadScope.allowingNetwork {
                #expect(ModelHub.offlineMode == false)

                // Ровно то, что делает конструктор движка при переключении модели.
                ModelDownloadScope.enableOfflineMode()

                // Загрузка ещё идёт — сеть обязана остаться открытой, иначе она упадёт с
                // `networkDisabled`, то есть тем самым «обрывом связи», ради которого и заведён
                // этот тип.
                #expect(ModelHub.offlineMode == false)
            }

            #expect(ModelHub.offlineMode == true)
        }
    }

    /// Прежняя реализация обнуляла счётчик, `defer` уводил его в `-1`, и переход `0→1`
    /// больше не наступал никогда — офлайн не снимался ни для одной следующей загрузки.
    @Test("после переключения модели во время загрузки следующая загрузка всё ещё видит сеть")
    func networkStillOpensAfterEngineConstructionDuringDownload() async throws {
        await GlobalOfflineModeGate.shared.withExclusiveAccess {
            ModelDownloadScope.resetForTesting()

            await ModelDownloadScope.allowingNetwork {
                ModelDownloadScope.enableOfflineMode()
            }
            #expect(ModelHub.offlineMode == true)

            await ModelDownloadScope.allowingNetwork {
                #expect(ModelHub.offlineMode == false)
            }
            #expect(ModelHub.offlineMode == true)
        }
    }
}
