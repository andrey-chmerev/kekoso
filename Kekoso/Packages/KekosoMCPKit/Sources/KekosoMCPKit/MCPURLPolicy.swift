//
//  MCPURLPolicy.swift
//  KekosoMCPKit
//

import Darwin
import Foundation

/// Граница SSRF для `transcribe_url` — единственное место, которое решает, можно ли по ссылке,
/// пришедшей от ИИ-агента, вообще идти в сеть.
///
/// Ссылка здесь — не то, что человек вставил в поле, а параметр вызова инструмента: агент мог
/// прочитать вредоносную инструкцию в чужом документе и попросить сходить на `169.254.169.254`
/// (облачные метаданные) или в адрес локальной сети. Поэтому проверка идёт в два шага, а не в
/// один: `https` и хост из allowlist отсекают явный мусор по строке, а резолв имени и проверка
/// **результата** резолва — то, что ловит настоящую атаку. Имя вида `evil.example.com` легально
/// резолвится в `127.0.0.1`; отказ только по строке хоста эту подмену не увидит.
///
/// `decide(url:resolve:)` — чистая функция без состояния и без памяти о предыдущих вызовах.
/// Это осознанный выбор ради редиректов: HTTP 30x с `Location`, ведущим на приватный адрес —
/// стандартный обход SSRF-фильтра, если довериться `URLSession` в режиме автоследования.
/// Правильная защита — `URLSessionTaskDelegate.willPerformHTTPRedirection`, который на каждый
/// редирект зовёт `decide(url:)` заново для нового адреса, а не полагается на то, что исходный
/// URL уже был проверен. Не будь `decide` чистой и вызываемой сколько угодно раз с одним и тем же
/// результатом на одинаковый вход — на такую переоценку рассчитывать было бы нельзя.
///
/// Второй источник правды по хостам YouTube — осознанное решение, не оплошность.
/// `YouTubeLinkLogic.isYouTubeHost` (`Kekoso/Kekoso/Core/YouTubeLinkLogic.swift`) уже разбирает
/// то же самое, но живёт в таргете приложения, а этот файл — в пакете `KekosoMCPKit` с нулевыми
/// зависимостями, который линкует изолированный MCP-хелпер: это гарантия компилятора, что хелпер
/// не утащит с собой `AppEnvironment`/SwiftUI, и её нельзя ослаблять ради переиспользования одной
/// функции. Параметр-предикат вместо своего списка выглядел бы переиспользованием, но на деле
/// был бы хуже: реальный список хостов зависел бы от того, не забыл ли вызывающий код передать
/// правильное замыкание, — а для SSRF-границы дефолт, который выглядит рабочим, но пропускает
/// произвольный хост, опаснее собственной короткой копии. Копия здесь стоит четырёх строковых
/// сравнений и не растёт сама по себе; тот, кто меняет распознавание хостов YouTube в одном
/// файле, обязан заглянуть и в другой — это записано в doc-комментарии обоих файлов, а не оставлено
/// на память. Если копии разойдутся, безопасное направление — то, что сузило allowlist, а не то,
/// что его расширило: эта граница обязана скорее отказать легитимной ссылке, чем пропустить чужую.
public nonisolated enum MCPURLPolicy {
    /// Решение по ссылке и (если отказ) конкретная причина — чтобы вызывающий код мог отличить
    /// «не тот протокол» от «не тот сервис» от «адрес резолвится в частную сеть», а не схлопывать
    /// всё в одно общее «нельзя».
    public enum Decision: Sendable, Hashable {
        case allowed
        case rejected(Reason)

        public var isAllowed: Bool {
            if case .allowed = self { return true }
            return false
        }
    }

    public enum Reason: Sendable, Hashable {
        /// Схема не `https` (`http`, `file`, `ftp`, произвольная).
        case scheme
        /// Хост отсутствует или не входит в allowlist YouTube.
        case host
        /// Имя не резолвировалось ни в один адрес.
        case unresolvedHost
        /// Хотя бы один из резолвнутых адресов — loopback, приватный диапазон или link-local.
        case privateAddress
    }

    /// Резолвер имени в список IP-адресов (в текстовом виде, IPv4 или IPv6) — внедряется
    /// параметром, а не вызывается напрямую внутри функции, чтобы тест мог подставить «это имя
    /// резолвится в 127.0.0.1» без обращения к настоящему DNS. По умолчанию — системный
    /// `getaddrinfo`, единственный источник правды о том, куда реально пойдёт запрос: сверять
    /// с публичными списками IP YouTube здесь нет смысла, они не документированы и меняются, а
    /// цель проверки — не «это точно YouTube», а «это точно не приватная сеть».
    public static func decide(
        url: URL,
        resolve: (String) -> [String] = systemResolve
    ) -> Decision {
        guard url.scheme?.lowercased() == "https" else {
            return .rejected(.scheme)
        }
        guard let host = url.host?.lowercased(), !host.isEmpty, isYouTubeHost(host) else {
            return .rejected(.host)
        }
        let addresses = resolve(host)
        guard !addresses.isEmpty else {
            return .rejected(.unresolvedHost)
        }
        guard !addresses.contains(where: isPrivateOrLocalAddress) else {
            return .rejected(.privateAddress)
        }
        return .allowed
    }

    // MARK: - Allowlist хостов

    /// Сравнение по границе домена, а не подстрокой: `youtube.com.evil.tld` оканчивается на
    /// `evil.tld`, а не на `.youtube.com`, и потому не проходит; `evil-youtube.com` не совпадает
    /// ни с `youtube.com`, ни с суффиксом `.youtube.com` — дефис не точка.
    private static func isYouTubeHost(_ host: String) -> Bool {
        host == "youtube.com" || host == "youtu.be" || host.hasSuffix(".youtube.com")
    }

    // MARK: - Резолв по умолчанию

    /// `getaddrinfo` + `getnameinfo(NI_NUMERICHOST)` — тот же путь, которым пойдёт настоящее
    /// сетевое обращение, поэтому это единственный резолвер, которому можно доверять при
    /// принятии решения (в отличие, например, от `/etc/hosts`, читаемого вручную).
    public nonisolated static func systemResolve(_ host: String) -> [String] {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var firstResult: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &firstResult) == 0, let first = firstResult else {
            return []
        }
        defer { freeaddrinfo(first) }

        var addresses: [String] = []
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                info.pointee.ai_addr, info.pointee.ai_addrlen,
                &buffer, socklen_t(buffer.count),
                nil, 0, NI_NUMERICHOST
            )
            if status == 0 {
                addresses.append(String(cString: buffer))
            }
            current = info.pointee.ai_next
        }
        return addresses
    }

    // MARK: - Проверка приватных диапазонов

    /// `true`, если адрес не должен быть достижим извне: loopback, приватные диапазоны RFC 1918,
    /// link-local (включая APIPA `169.254.0.0/16` — тот же диапазон, куда отдаёт себя AWS/GCP
    /// metadata endpoint `169.254.169.254`) или их аналоги в IPv6.
    private static func isPrivateOrLocalAddress(_ address: String) -> Bool {
        var ipv4 = in_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            return isPrivateIPv4(ipv4)
        }
        var ipv6 = in6_addr()
        if address.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            return isPrivateIPv6(ipv6)
        }
        // Резолвер по контракту отдаёт только валидные текстовые адреса (см. NI_NUMERICHOST);
        // строка, которая не парсится ни как IPv4, ни как IPv6, — повод отказать, а не пропустить.
        return true
    }

    private static func isPrivateIPv4(_ address: in_addr) -> Bool {
        let octets = withUnsafeBytes(of: address.s_addr) { Array($0) }
        switch octets[0] {
        case 127:
            return true // 127.0.0.0/8 — loopback
        case 10:
            return true // 10.0.0.0/8
        case 172:
            return (16...31).contains(octets[1]) // 172.16.0.0/12
        case 192:
            return octets[1] == 168 // 192.168.0.0/16
        case 169:
            return octets[1] == 254 // 169.254.0.0/16 — link-local, включая cloud metadata
        default:
            return false
        }
    }

    private static func isPrivateIPv6(_ address: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        guard bytes.count == 16 else { return true }

        if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
            return true // ::1 — loopback
        }
        if bytes[0] & 0xFE == 0xFC {
            return true // fc00::/7 — unique local, аналог RFC 1918 в IPv6
        }
        if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80 {
            return true // fe80::/10 — link-local
        }
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            // ::ffff:a.b.c.d — IPv4-адрес, обёрнутый в IPv6; частый обходной путь того же
            // SSRF-фильтра, если проверять только «настоящий» IPv6-вид адреса.
            let mapped = in_addr(s_addr: UInt32(bytes[12]) | UInt32(bytes[13]) << 8 |
                UInt32(bytes[14]) << 16 | UInt32(bytes[15]) << 24)
            return isPrivateIPv4(mapped)
        }
        return false
    }
}
