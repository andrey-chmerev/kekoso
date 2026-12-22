//
//  MCPHandshake.swift
//  KekosoMCP
//

import Foundation
import KekosoMCPKit

/// Условия, при которых хелпер отвечает на рукопожатие, — всё, что для этого нужно знать
/// самому процессу. Ответы собирает `MCPDispatchLogic.handshakeResponse`
/// (`KekosoMCPKit/MCPHandshakeLogic.swift`), маршрут выбирает `MCPDispatchLogic.route`
/// (`KekosoMCPKit/MCPHelperRouting.swift`), исполняет `MCPServerLoop` — здесь не остаётся
/// ни решения, ни цикла чтения, только один факт о сборке.
///
/// Рукопожатие (`initialize`, `notifications/initialized`, `tools/list`, `server/discover`)
/// хелпер отвечает **сам**, не поднимая приложение Kekoso вовсе. Причина — предельно
/// конкретный таймер: Codex по умолчанию убивает MCP-сервер, если тот не ответил на
/// рукопожатие за 10 секунд (`startup_timeout_sec`), а холодный старт Kekoso с загрузкой
/// модели Parakeet в это никогда не уложится. Откладывая подъём приложения до первого
/// реального `tools/call`, хелпер переходит на другой лимит: у stdio-серверов Claude Code нет
/// таймаута на отдельный запрос вовсе, только 30-минутный простой сессии целиком.
///
/// **Почему здесь больше нет собственного цикла чтения.** Раньше этот тип сам читал stdin
/// и отвечал на рукопожатие, оставляя `tools/call` без ответа «до появления моста». Мост
/// появился, но два цикла чтения над одним дескриптором невозможны в принципе — они
/// поделили бы входной поток между собой, — поэтому цикл в процессе ровно один
/// (`MCPServerLoop.run`), а рукопожатие стало одним из двух его маршрутов.
public enum MCPHandshake {
    /// Доступность YouTube-загрузчика — берётся из `KekosoMCPKit`, а не вычисляется заново:
    /// пакет кода приложения хелперу не виден, но `MCPYouTubeAvailability` (`KekosoMCPKit/
    /// MCPYouTubeAvailability.swift`) линкуют оба таргета, так что `#if SETAPP` для этого
    /// признака остаётся ровно в одном файле — приложение читает то же самое значение через
    /// `YouTubeAvailability.isEnabled` (`Kekoso/Kekoso/Infrastructure/YouTubeAvailability.swift`).
    static let youTubeAvailable: Bool = MCPYouTubeAvailability.isEnabled
}
