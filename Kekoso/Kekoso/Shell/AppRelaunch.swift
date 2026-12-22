//
//  AppRelaunch.swift
//  Kekoso
//

import AppKit
import Foundation
import os

/// Как перезапустить приложение самому себе.
///
/// Нужно ровно там, где разрешение уже выдано, а процесс его не видит: `AXIsProcessTrusted()`
/// и `CGPreflightPostEventAccess()` отвечают из кеша, взятого при старте, и человек, честно
/// включивший тумблер, упирается в неизменившийся статус (поле 2026-09-02, онбординг).
/// Перезапуск — единственное, что этот кеш точно сбрасывает, и приложение обязано предложить
/// его само, а не ждать, пока человек догадается закрыть окно и открыть заново.
nonisolated enum RelaunchLogic {
    /// Команда для `/bin/sh -c`, которая дожидается выхода текущего процесса и только потом
    /// открывает приложение снова.
    ///
    /// Ждать обязательно, и не ради приличия: копия, запущенная раньше, чем ушла старая,
    /// увидит работающее приложение и уступит ему место (`SingleInstanceGuard`) — то есть
    /// «перезапуск» закрыл бы приложение совсем. `kill -0` — проверка существования процесса
    /// без сигнала, ровно то, что здесь и требуется.
    ///
    /// Путь бандла подставляется в одинарных кавычках с экранированием собственных кавычек:
    /// приложение может лежать в папке с пробелом или апострофом в имени, и без этого команда
    /// разъехалась бы на аргументы по пробелу.
    static func waitAndReopenCommand(pid: Int32, bundlePath: String) -> String {
        "while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done; /usr/bin/open \(quoted(bundlePath))"
    }

    /// Строка в одинарных кавычках для `sh`. Апостроф внутри закрывает кавычку, вставляет
    /// экранированный апостроф и открывает кавычку заново — канонический приём `'\''`.
    static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Исполнение перезапуска — всё, что `RelaunchLogic` намеренно не знает: свой pid, путь бандла,
/// запуск сторожа и завершение самого себя.
@MainActor
enum AppRelaunch {
    private static let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "relaunch")

    /// Перезапускает приложение: сторож ждёт выхода этого процесса и открывает бандл заново.
    ///
    /// Сторож — отдельный `/bin/sh`, а не `NSWorkspace.openApplication` отсюда: открывать себя,
    /// ещё не завершившись, бессмысленно (Launch Services просто активирует уже работающую
    /// копию), а завершиться и потом что-то сделать процесс уже не может — некому.
    static func relaunch() {
        let bundlePath = Bundle.main.bundleURL.path
        let command = RelaunchLogic.waitAndReopenCommand(
            pid: ProcessInfo.processInfo.processIdentifier,
            bundlePath: bundlePath
        )

        let watchdog = Process()
        watchdog.executableURL = URL(fileURLWithPath: "/bin/sh")
        watchdog.arguments = ["-c", command]

        do {
            try watchdog.run()
        } catch {
            // Перезапуститься не вышло — но выходить из-за этого нельзя: человек остался бы
            // без приложения вместо того, чтобы получить его заново.
            logger.error("relaunch watchdog failed to start: \(String(describing: error), privacy: .public)")
            return
        }

        logger.info("relaunching")
        NSApp.terminate(nil)
    }
}
