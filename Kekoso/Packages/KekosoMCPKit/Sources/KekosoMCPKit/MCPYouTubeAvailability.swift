//
//  MCPYouTubeAvailability.swift
//  KekosoMCPKit
//

/// Единственный `#if SETAPP`, решающий, доступна ли YouTube-ветка (R21) — общий источник для
/// приложения и хелпера `kekoso-mcp`, оба линкуют этот пакет.
///
/// Раньше признак жил в двух независимых местах: `YouTubeAvailability.isEnabled`
/// (`Kekoso/Kekoso/Infrastructure/YouTubeAvailability.swift`, виден только приложению) и второй
/// такой же `#if SETAPP` внутри `MCPHandshake.swift` (коду приложения хелпер не видит, поэтому
/// решение было продублировано текстуально). Оба места пришлось бы синхронизировать руками при
/// любом изменении условия — та же ошибка, которую в этой же фиче уже однажды исправили для
/// списка ревизий handshake-протокола (`MCPDispatchLogic.knownRevisions` — раньше жил в двух
/// местах, теперь читается оттуда обоими потребителями). Здесь решение принимается ровно один
/// раз: и `YouTubeAvailability.isEnabled` в приложении, и `MCPHandshake.youTubeAvailable`
/// в хелпере читают именно это значение, не расставляя свой собственный `#if SETAPP`.
public nonisolated enum MCPYouTubeAvailability {
    public static let isEnabled: Bool = {
        #if SETAPP
        false
        #else
        true
        #endif
    }()
}
