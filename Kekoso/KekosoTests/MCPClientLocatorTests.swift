//
//  MCPClientLocatorTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// `MCPClientLocator` — поиск трёх ИИ-клиентов на этой машине по bundle id и перебору
/// известных путей установки, никогда через `PATH`: у GUI-процесса Kekoso `PATH` урезан
/// `launchd` до системного минимума (`launchctl getenv PATH` у GUI-приложений пуст), поэтому
/// `claude`/`codex`, стоящие в `~/.local/bin` или Homebrew, поиском через `PATH` не найти
/// в принципе — отсюда требование R27. Все фейки ниже подставляют полностью свои пути и
/// свои ответы на bundle id, так что сьют одинаково зелёный и на машине разработчика,
/// и на чистой машине без единого установленного клиента.
@Suite("MCPClientLocator — поиск ИИ-клиентов на машине")
struct MCPClientLocatorTests {
    /// Проверка файловой системы целиком в памяти теста — реальный диск не участвует.
    private struct FakeFileChecker: MCPClientFileChecking {
        var existingPaths: Set<String> = []
        var symlinkTargets: [String: String] = [:]

        func fileExists(atPath path: String) -> Bool {
            existingPaths.contains(path)
        }

        func resolvedPath(atPath path: String) -> String {
            symlinkTargets[path] ?? path
        }
    }

    /// Поиск приложения по bundle id целиком в памяти теста — реальный Launch Services
    /// машины, где выполняется сьют, не участвует.
    private struct FakeBundleLocator: MCPClientBundleLocating {
        var pathsByBundleIdentifier: [String: String] = [:]

        func applicationPath(bundleIdentifier: String) -> String? {
            pathsByBundleIdentifier[bundleIdentifier]
        }
    }

    @Test("Claude Code ищется по переданному списку путей, а не по PATH процесса")
    func claudeCodeUsesInjectedCandidatePathsOnly() {
        let fakePath = "/fake/only/known/to/this/test/claude"
        let locator = MCPClientLocator(
            claudeCodeCandidatePaths: [fakePath],
            fileChecker: FakeFileChecker(existingPaths: [fakePath]),
            bundleLocator: FakeBundleLocator()
        )

        #expect(locator.locate(.claudeCode) == .found(path: fakePath))
    }

    @Test("Симлинк claude резолвится до настоящего бинарника")
    func claudeCodeSymlinkResolvesToRealBinary() {
        let symlinkPath = "/fake/.local/bin/claude"
        let realPath = "/fake/npm/lib/node_modules/@anthropic-ai/claude-code/cli.js"
        let locator = MCPClientLocator(
            claudeCodeCandidatePaths: [symlinkPath],
            fileChecker: FakeFileChecker(existingPaths: [symlinkPath], symlinkTargets: [symlinkPath: realPath]),
            bundleLocator: FakeBundleLocator()
        )

        #expect(locator.locate(.claudeCode) == .found(path: realPath))
    }

    @Test("Codex находится внутри бандла ChatGPT, хотя в PATH его нет")
    func codexIsFoundInsideChatGPTBundle() {
        let bundlePath = "/Applications/ChatGPT.app"
        let cliPath = "\(bundlePath)/Contents/Resources/codex"
        let locator = MCPClientLocator(
            claudeCodeCandidatePaths: [],
            fileChecker: FakeFileChecker(existingPaths: [cliPath]),
            bundleLocator: FakeBundleLocator(pathsByBundleIdentifier: ["com.openai.codex": bundlePath])
        )

        #expect(locator.locate(.codex) == .found(path: cliPath))
    }

    @Test("Одного бандла ChatGPT без CLI внутри недостаточно — codex это CLI, а не витрина")
    func chatGPTBundleAloneIsNotEnoughWithoutCLIInside() {
        let bundlePath = "/Applications/ChatGPT.app"
        let locator = MCPClientLocator(
            claudeCodeCandidatePaths: [],
            fileChecker: FakeFileChecker(),
            bundleLocator: FakeBundleLocator(pathsByBundleIdentifier: ["com.openai.codex": bundlePath])
        )

        #expect(locator.locate(.codex) == .notFound)
    }

    @Test("Claude Desktop ищется по bundle id, а не по файловому пути")
    func claudeDesktopIsFoundByBundleIdentifier() {
        let appPath = "/Applications/Claude.app"
        let locator = MCPClientLocator(
            claudeCodeCandidatePaths: [],
            fileChecker: FakeFileChecker(),
            bundleLocator: FakeBundleLocator(pathsByBundleIdentifier: ["com.anthropic.claudefordesktop": appPath])
        )

        #expect(locator.locate(.claudeDesktop) == .found(path: appPath))
    }

    @Test("Ненайденный клиент даёт notFound честно — не пустоту и не ошибку")
    func missingClientReportsNotFoundHonestly() {
        let locator = MCPClientLocator(
            claudeCodeCandidatePaths: ["/fake/does/not/exist/claude"],
            fileChecker: FakeFileChecker(),
            bundleLocator: FakeBundleLocator()
        )

        #expect(locator.locate(.claudeCode) == .notFound)
        #expect(locator.locate(.claudeDesktop) == .notFound)
        #expect(locator.locate(.codex) == .notFound)
    }
}
