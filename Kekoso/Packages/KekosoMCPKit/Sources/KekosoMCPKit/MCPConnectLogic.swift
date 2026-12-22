//
//  MCPConnectLogic.swift
//  KekosoMCPKit
//

import Foundation

/// Чистая часть подъёма клиентского соединения хелпера `kekoso-mcp` с работающим
/// приложением (R5/R6): путь сокета, проверка лимита `sun_path` и решение «продолжать
/// опрос / сдаться».
///
/// Всё, что трогает настоящие сокеты и Launch Services, живёт в `KekosoMCP/MCPSocketClient.swift`
/// и `KekosoMCP/MCPAppLauncher.swift` — тестовая цель `KekosoTests` не линкует таргет хелпера
/// и не может дотянуться до кода, оставленного только там (тот же приём, каким разведены
/// `MCPStdio`/`MCPStdioLogic`).
public nonisolated enum MCPConnectLogic {
    /// Имя каталога Application Support приложения — тот же bundle id, которым уже пользуется
    /// `MCPSocketServer.socketPath` и `MCPHelperBundlingTests` на стороне приложения. Хелпер не
    /// может прочитать это имя из `Bundle.main` (его собственный bundle id —
    /// `app.kekoso.Kekoso.mcp`, не `app.kekoso.Kekoso`), поэтому обе стороны провода обязаны
    /// заранее договориться о строке, а не выводить её друг у друга.
    public static let hostApplicationSupportDirectoryName = "app.kekoso.Kekoso"

    /// Имя файла сокета — совпадает с `MCPSocketServer.socketFileName`.
    public static let socketFileName = "mcp.sock"

    /// Полный путь сокета, вычисленный из каталога Application Support пользователя.
    public static func socketPath(applicationSupportDirectory: URL) -> String {
        applicationSupportDirectory
            .appendingPathComponent(hostApplicationSupportDirectoryName, isDirectory: true)
            .appendingPathComponent(socketFileName)
            .path
    }

    /// Что не позволило установить соединение с приложением — ровно та классификация,
    /// которую стоит показать агенту, а не разработчику в логах.
    public enum ConnectError: Error, Equatable, Sendable {
        /// Путь сокета не умещается в `sockaddr_un.sun_path` целиком.
        case socketPathTooLong(path: String, length: Int, limit: Int)
        /// Launch Services отказал поднять приложение (типично — чистый SSH без залогиненной
        /// GUI-сессии) либо у хелпера нет надёжного пути к `.app`, из которого его запустили.
        case launchServicesUnavailable
        /// Приложение подняли, но сокет так и не стал слушать за отведённый потолок опроса.
        case timedOutWaitingForApp(afterSeconds: TimeInterval)
    }

    /// Лимит `sockaddr_un.sun_path` в байтах, включая завершающий ноль, — то же число, каким
    /// руководствуется `MCPSocketServer.makeSocketAddress` на другом конце провода. Клиент
    /// обязан отказаться сам и заранее, до попытки собрать `sockaddr_un`: усечённый путь
    /// означал бы, что клиент стучится не в тот сокет, что заявлен, — а это разошлось бы
    /// куда тише, чем явная ошибка здесь и сейчас.
    public static let socketPathByteLimit = 104

    /// Проверяет путь сокета на лимит `sun_path` **явно**, не полагаясь на то, что усечение
    /// (если бы `sockaddr_un` его допускал) когда-нибудь всплывёт само. На обычном имени
    /// пользователя запас есть (`MCPHelperBundlingTests` фиксирует 69 из 104 байт), но
    /// длинное имя пользователя или домашний каталог этот запас съедает.
    public static func validateSocketPathLength(_ path: String) throws {
        let byteCount = path.utf8.count + 1 // + завершающий ноль
        guard byteCount <= socketPathByteLimit else {
            throw ConnectError.socketPathTooLong(
                path: path, length: byteCount - 1, limit: socketPathByteLimit - 1
            )
        }
    }

    /// Потолок опроса сокета после запуска приложения — минуты, а не секунды-догадка.
    ///
    /// 10-секундный лимит Codex (`startup_timeout_sec`) относится только к ответу на
    /// рукопожатие MCP (`initialize`/`tools/list`/`server/discover`), а его хелпер уже
    /// обслуживает сам, без подъёма приложения, в `MCPHandshake.run()` — этот код туда вовсе
    /// не попадает. `tools/call` — единственный запрос, что доходит до опроса сокета —
    /// у Claude Code персонального таймера не имеет вовсе, только 30-минутный простой сессии
    /// целиком. Холодный старт Kekoso с загрузкой модели распознавания (Parakeet) может
    /// занимать десятки секунд, поэтому потолок здесь измеряется в минутах, но всё же конечен:
    /// зависший процесс приложения не должен подвесить агента навсегда.
    public static let pollingCeiling: TimeInterval = 120

    /// Интервал между попытками подключения во время опроса.
    public static let pollingInterval: TimeInterval = 0.5

    /// Решение «продолжать опрос сокета или сдаться» — чистое, чтобы граница потолка
    /// проверялась тестом без единого настоящего сокета или запуска приложения.
    public static func shouldContinuePolling(elapsed: TimeInterval, ceiling: TimeInterval = pollingCeiling) -> Bool {
        elapsed < ceiling
    }

    /// Каталог `.app`, из которого запущен хелпер, вычисленный из его собственного
    /// исполняемого файла: `Contents/MacOS/kekoso-mcp` лежит внутри `Kekoso.app` ровно на три
    /// уровня выше (та же раскладка, которую стережёт `MCPHelperBundlingTests` на стороне
    /// приложения). Не через `Bundle.main`: для голого Mach-O внутри `Contents/MacOS` чужого
    /// бандла его разрешение не гарантировано стабильно, тогда как собственное расположение
    /// хелпера в бандле — контракт, зафиксированный фазой Copy Files проекта.
    ///
    /// - Returns: `nil`, если исполняемый файл лежит не там, где ожидает раскладка
    ///   (`pathExtension` последнего уровня не `"app"`) — вызывающий обязан сообщить об этом
    ///   агенту явно, а не попытаться запустить произвольный путь наугад.
    public static func hostApplicationBundleURL(fromHelperExecutable executableURL: URL) -> URL? {
        let appBundleURL = executableURL
            .deletingLastPathComponent() // MacOS
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // Kekoso.app
        guard appBundleURL.pathExtension == "app" else { return nil }
        return appBundleURL
    }
}

extension MCPConnectLogic.ConnectError: LocalizedError {
    /// Английский текст — то, что увидит агент, а не разработчик; см. конвенцию проекта
    /// (тексты для агента только на английском, симметрично `MCPWireError.errorDescription`).
    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong(let path, let length, let limit):
            return "Kekoso MCP socket path '\(path)' is \(length) bytes, over the \(limit)-byte sun_path limit. " +
                "Shorten your macOS username or home directory path."
        case .launchServicesUnavailable:
            return "Kekoso could not be launched automatically. Please open Kekoso yourself and try again."
        case .timedOutWaitingForApp(let afterSeconds):
            return "Kekoso did not become ready within \(Int(afterSeconds)) seconds after launch. " +
                "Please open Kekoso yourself and try again."
        }
    }
}
