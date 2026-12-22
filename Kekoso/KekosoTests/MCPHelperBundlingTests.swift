//
//  MCPHelperBundlingTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation

/// Стережёт присутствие хелпера `kekoso-mcp` внутри собранного бандла.
///
/// Сьют проверяет не код, а устройство проекта — фазу Copy Files и явную зависимость
/// таргетов, которые живут в `project.pbxproj` и не подтверждаются больше ничем. Пропажа
/// фазы копирования не ломает ни сборку, ни один другой тест: приложение соберётся,
/// запустится и будет работать. Обнаружилось бы это у пользователя — командой `claude mcp
/// add`, которая записала бы в конфиг путь к несуществующему файлу, и клиент молча
/// не смог бы поднять сервер.
///
/// Тестовая цель размещается в приложении (`TEST_HOST`), поэтому `Bundle.main` здесь —
/// это `Kekoso.app`, и путь до вложенного бинаря совпадает с тем, который приложение
/// пропишет в конфиг клиента.
@Suite("kekoso-mcp — вложенный бинарь в бандле")
struct MCPHelperBundlingTests {
    private var helperURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("MacOS")
            .appendingPathComponent("kekoso-mcp")
    }

    @Test("Хелпер лежит в Contents/MacOS собранного приложения")
    func helperIsBundled() {
        #expect(FileManager.default.fileExists(atPath: helperURL.path))
    }

    @Test("Хелпер исполняемый")
    func helperIsExecutable() {
        #expect(FileManager.default.isExecutableFile(atPath: helperURL.path))
    }

    // Путь к сокету собирается из имени бандла и уезжает в структуру `sockaddr_un`,
    // у которой поле `sun_path` ограничено 104 байтами. На обычном имени пользователя
    // запас есть (69 байт из 104), но он конечен: длинное имя его съест. Проверка стоит
    // здесь, а не в коде сокета, потому что провал должен быть виден на сборке, а не
    // на первом вызове инструмента у конкретного человека.
    @Test("Путь к сокету умещается в лимит sun_path")
    func socketPathFitsSunPath() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        guard let base = support.first else {
            Issue.record("Каталог Application Support недоступен")
            return
        }
        let socketPath = base
            .appendingPathComponent("app.kekoso.Kekoso")
            .appendingPathComponent("mcp.sock")
            .path
        #expect(socketPath.utf8.count < 104)
    }
}
