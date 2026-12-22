//
//  RelaunchLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты команды перезапуска. Сам перезапуск (`AppRelaunch.relaunch`) не проверяется — он по
/// построению завершает процесс, а вот команда, которую он отдаёт сторожу, обязана быть
/// правильной: ошибка здесь означает приложение, которое закрылось и не открылось.
@Suite("Перезапуск приложения (RelaunchLogic)")
struct RelaunchLogicTests {
    @Test("сторож ждёт выхода процесса и только потом открывает приложение")
    func watchdogWaitsForTheProcessToExit() {
        let command = RelaunchLogic.waitAndReopenCommand(pid: 4242, bundlePath: "/Applications/Kekoso.app")

        // Порядок здесь — не стиль: копия, запущенная раньше, чем ушла старая, увидит
        // работающее приложение и уступит ему место (`SingleInstanceGuard`), то есть
        // «перезапуск» закрыл бы приложение совсем.
        let waitPosition = try? #require(command.range(of: "kill -0 4242")?.lowerBound)
        let openPosition = try? #require(command.range(of: "/usr/bin/open")?.lowerBound)
        #expect(waitPosition != nil && openPosition != nil)
        if let waitPosition, let openPosition {
            #expect(waitPosition < openPosition)
        }
    }

    @Test("путь с пробелом не разъезжается на два аргумента")
    func pathWithSpaceStaysOneArgument() {
        let command = RelaunchLogic.waitAndReopenCommand(
            pid: 1,
            bundlePath: "/Users/me/My Apps/Kekoso.app"
        )

        #expect(command.hasSuffix("'/Users/me/My Apps/Kekoso.app'"))
    }

    @Test("апостроф в пути экранируется, а не обрывает кавычку")
    func apostropheInPathIsEscaped() {
        // Папка вида `/Users/me/User's apps` — законное имя, и незакрытая кавычка сделала бы
        // из команды мусор, который `sh` выполнит непредсказуемо.
        #expect(RelaunchLogic.quoted("/Users/me/User's apps/Kekoso.app")
            == "'/Users/me/User'\\''s apps/Kekoso.app'")
    }
}
