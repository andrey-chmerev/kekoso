//
//  MCPPackageLinkTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import KekosoMCPKit

/// Проверяет саму границу модуля, а не логику: пакет подключён к обоим таргетам и виден
/// оттуда, откуда должен быть виден.
///
/// Сьют выглядит тривиальным и таким и задуман. Смысл его в том, что подключение локального
/// пакета живёт в `project.pbxproj` — файле, который правится руками и не проверяется ничем
/// другим. Отвалившаяся ссылка на пакет проявилась бы иначе: десятком ошибок «no such module»
/// в чужих файлах на середине следующей волны.
@Suite("KekosoMCPKit — граница модуля")
struct MCPPackageLinkTests {
    @Test("Пакет виден из тестовой цели и отдаёт версию протокола провода")
    func moduleIsLinked() {
        #expect(KekosoMCPKit.wireProtocolVersion >= 1)
    }
}
