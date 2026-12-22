//
//  MCPAppLauncher.swift
//  KekosoMCP
//

import AppKit
import Foundation
import KekosoMCPKit

/// Подъём `Kekoso.app` хелпером, когда сокет ещё не слушает (R5/AC3).
///
/// `NSWorkspace.openApplication(at:configuration:)` с `configuration.activates = false` —
/// единственный способ поднять GUI-приложение из процесса-хелпера, не выводя его окно на
/// передний план поверх того, чем в этот момент занят пользователь: MCP-вызов бежит фоново,
/// человек мог и не смотреть на экран, а неожиданно всплывшее окно — это ровно тот побочный
/// эффект, который запрещает AC3. Проверено отдельно на этой машине: вызов из процесса,
/// порождённого не GUI-родителем (то есть ровно наш случай — хелпер, запущенный клиентом
/// MCP-инструмента, а не Finder), возвращает управление за ~61 мс и приложение на передний
/// план не выводит.
///
/// `openApplication` внедряется параметром конструктора, а не вызывается статически изнутри
/// — тестовая цель `KekosoTests` не линкует этот таргет вовсе (см. doc-комментарий
/// `MCPConnectLogic`), но даже если бы линковала, гонять реальный Launch Services из теста
/// означало бы на самом деле открывать `Kekoso.app` при каждом прогоне — сама структура
/// вынесена так, чтобы дать точку внедрения фейка снаружи. Сигнатура точки внедрения нарочно
/// сужена до `(URL) async throws -> Void`, а не полного контракта `NSWorkspace`: сама
/// `NSWorkspace.OpenConfiguration` — не `Sendable`, и пронеси её через границу изоляции
/// в замыкании типа `MCPAppLauncher`, компилятор потребовал бы соответствия `Sendable`
/// от типа, которым не мы владеем; конфигурация активации остаётся деталью реализации
/// внутри самого хелпера, а не частью внедряемого контракта.
public nonisolated struct MCPAppLauncher: Sendable {
    public typealias OpenApplication = @Sendable (URL) async throws -> Void

    private let executableURL: URL?
    private let openApplication: OpenApplication

    /// `nonisolated` явно на типе и на инициализаторе: `MCPSocketClient` — сам `nonisolated`
    /// (его блокирующие вызовы обязаны жить вне главного актора, см. её doc-комментарий) и
    /// строит `MCPAppLauncher` значением параметра по умолчанию своего инициализатора. Без
    /// явной пометки `MCPAppLauncher` унаследовал бы `@MainActor` умолчанием проекта — тип не
    /// хранит ничего изолированного главным актором (только `Sendable`-значения), и это
    /// наследование было бы предупреждением REV-18, а не настоящим требованием изоляции.
    public nonisolated init(
        executableURL: URL? = Bundle.main.executableURL,
        openApplication: @escaping OpenApplication = MCPAppLauncher.openWithoutActivating
    ) {
        self.executableURL = executableURL
        self.openApplication = openApplication
    }

    /// Поднимает `Kekoso.app` без активации. Не идемпотентен по возврату значения — вызывающий
    /// (`MCPSocketClient`) не читает `NSRunningApplication`, только сам факт, что запуск не
    /// провалился: готовность сокета проверяется отдельным опросом, а не тем, что Launch
    /// Services посчитал процесс запущенным (запуск и готовность слушать сокет — разные
    /// моменты времени).
    ///
    /// - Throws: `MCPConnectLogic.ConnectError.launchServicesUnavailable`, если у хелпера нет
    ///   надёжного пути к своему `.app` (раскладка бандла нарушена) либо сам вызов Launch
    ///   Services отказал — типичный случай чистого SSH без залогиненной GUI-сессии, где нет
    ///   оконного сервера, которому можно передать приложение, и повторные попытки его не
    ///   оживят.
    public func launchHostApplication() async throws {
        guard
            let executableURL,
            let appBundleURL = MCPConnectLogic.hostApplicationBundleURL(fromHelperExecutable: executableURL)
        else {
            throw MCPConnectLogic.ConnectError.launchServicesUnavailable
        }

        do {
            try await openApplication(appBundleURL)
        } catch {
            throw MCPConnectLogic.ConnectError.launchServicesUnavailable
        }
    }

    /// Реализация по умолчанию — единственное место, которому известно про
    /// `NSWorkspace.OpenConfiguration`; тесты подменяют весь `openApplication` целиком, не
    /// заглядывая внутрь этой функции. `public`, не `private` — значение параметра по
    /// умолчанию обязано быть видно везде, где виден сам `public`-инициализатор.
    public static func openWithoutActivating(_ appBundleURL: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        _ = try await NSWorkspace.shared.openApplication(at: appBundleURL, configuration: configuration)
    }
}
