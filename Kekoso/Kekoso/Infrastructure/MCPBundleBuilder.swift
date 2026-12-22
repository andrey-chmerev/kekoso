//
//  MCPBundleBuilder.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Собирает `.mcpb` — архив zip с `manifest.json` внутри — для установки расширения
/// в Claude Desktop через штатный диалог.
///
/// `.mcpb` — не наш формат, а формат самого клиента: открытый через `NSWorkspace.open`,
/// он запускает нативный установщик расширения Claude Desktop, и это единственный способ
/// поставить сервер туда, не трогая `claude_desktop_config.json` напрямую (тот файл
/// приложением не правится вовсе — см. `MCPClientInstaller`).
///
/// Сборка через `/usr/bin/zip`, а не через собственный код архивации: это системная утилита,
/// присутствующая на любом Mac, и её поведение не требует собственного тестирования — тест
/// на этот файл проверяет генерацию `manifest.json`, а на корректность архива полагается
/// на системный `zip`/`unzip`.
enum MCPBundleBuilder {
    enum BuildError: Error {
        /// `/usr/bin/zip` завершился с ненулевым кодом — архив не собран.
        case zipFailed(status: Int32)
    }

    /// Строит `.mcpb`-файл в указанном каталоге назначения и возвращает путь к готовому
    /// файлу. Промежуточный каталог с `manifest.json` создаётся во временном подкаталоге
    /// и удаляется сразу после архивации — наружу уходит только готовый `.mcpb`.
    static func buildBundle(
        entry: MCPClientConfigLogic.MCPClientEntry,
        destinationDirectory: URL
    ) throws -> URL {
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        let workDirectory = destinationDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        let manifestText = MCPClientConfigLogic.claudeDesktopManifestText(for: entry)
        let manifestURL = workDirectory.appendingPathComponent("manifest.json")
        try manifestText.write(to: manifestURL, atomically: true, encoding: .utf8)

        let bundleURL = destinationDirectory.appendingPathComponent("\(MCPClientConfigLogic.entryName).mcpb")
        try zipManifest(at: manifestURL, into: bundleURL)
        return bundleURL
    }

    private static func zipManifest(at manifestURL: URL, into bundleURL: URL) throws {
        if FileManager.default.fileExists(atPath: bundleURL.path) {
            try FileManager.default.removeItem(at: bundleURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = manifestURL.deletingLastPathComponent()
        process.arguments = ["-q", bundleURL.path, manifestURL.lastPathComponent]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw BuildError.zipFailed(status: process.terminationStatus)
        }
    }
}
