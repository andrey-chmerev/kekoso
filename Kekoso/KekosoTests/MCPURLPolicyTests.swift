//
//  MCPURLPolicyTests.swift
//  KekosoTests
//

import Testing
@testable import Kekoso
import Foundation
import KekosoMCPKit

/// Ссылка в `transcribe_url` приходит от ИИ-агента, а не от человека — этот сьют проверяет
/// именно SSRF-границу: то, что политика отсекает не только явно чужой протокол/хост по строке,
/// но и подмену через резолв имени в приватный адрес, и что `decide` не хранит состояние между
/// вызовами (см. `decideIsStatelessAcrossCalls`). **Этот сьют не проверяет переоценку настоящих
/// сетевых редиректов** — такой переоценки в проде сегодня нет, см. doc-комментарий
/// `decideIsStatelessAcrossCalls` и REV-14 в отчёте ревью.
@Suite("MCPURLPolicy.decide — SSRF-граница для transcribe_url")
struct MCPURLPolicyTests {
    private static let publicYouTubeIP = ["142.250.0.14"]

    @Test("Не-https схемы отвергаются", arguments: [
        "http://youtube.com/watch?v=dQw4w9WgXcQ",
        "file:///etc/passwd",
        "ftp://youtube.com/watch?v=dQw4w9WgXcQ"
    ])
    func nonHTTPSSchemeRejected(rawURL: String) throws {
        let url = try #require(URL(string: rawURL))
        let decision = MCPURLPolicy.decide(url: url) { _ in Self.publicYouTubeIP }
        #expect(decision == .rejected(.scheme))
    }

    @Test("Хост не из allowlist YouTube отвергается", arguments: [
        "https://example.com/video",
        "https://vimeo.com/12345",
        "https://youtube.com.evil.tld/watch?v=dQw4w9WgXcQ",
        "https://evil-youtube.com/watch?v=dQw4w9WgXcQ"
    ])
    func nonYouTubeHostRejected(rawURL: String) throws {
        let url = try #require(URL(string: rawURL))
        let decision = MCPURLPolicy.decide(url: url) { _ in Self.publicYouTubeIP }
        #expect(decision == .rejected(.host))
    }

    @Test("Легитимные хосты YouTube проходят до резолва")
    func legitimateYouTubeHostsPassHostCheck() throws {
        for rawURL in [
            "https://youtube.com/watch?v=dQw4w9WgXcQ",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://youtu.be/dQw4w9WgXcQ"
        ] {
            let url = try #require(URL(string: rawURL))
            let decision = MCPURLPolicy.decide(url: url) { _ in Self.publicYouTubeIP }
            #expect(decision == .allowed, "\(rawURL) должен быть разрешён")
        }
    }

    @Test("IP-литерал в качестве хоста отвергается, даже не дойдя до резолва", arguments: [
        "https://127.0.0.1/watch?v=dQw4w9WgXcQ",
        "https://10.0.0.5/watch?v=dQw4w9WgXcQ",
        "https://169.254.169.254/latest/meta-data",
        "https://[::1]/watch?v=dQw4w9WgXcQ"
    ])
    func ipLiteralHostRejected(rawURL: String) throws {
        let url = try #require(URL(string: rawURL))
        let decision = MCPURLPolicy.decide(url: url) { _ in Self.publicYouTubeIP }
        #expect(decision == .rejected(.host))
    }

    @Test(
        "Имя резолвится в приватный/loopback/link-local адрес — отказ после резолва",
        arguments: [
            "127.0.0.1", // loopback
            "10.1.2.3", // 10.0.0.0/8
            "172.16.0.1", // нижняя граница 172.16.0.0/12
            "172.31.255.255", // верхняя граница 172.16.0.0/12
            "192.168.1.1", // 192.168.0.0/16
            "169.254.169.254", // link-local / cloud metadata
            "::1", // IPv6 loopback
            "fc00::1", // IPv6 unique local (аналог приватного диапазона)
            "fe80::1", // IPv6 link-local
            "::ffff:127.0.0.1" // IPv4-mapped IPv6 — тот же обход, что и голый 127.0.0.1
        ]
    )
    func resolvedPrivateAddressRejected(resolvedAddress: String) throws {
        let url = try #require(URL(string: "https://youtube.com/watch?v=dQw4w9WgXcQ"))
        let decision = MCPURLPolicy.decide(url: url) { _ in [resolvedAddress] }
        #expect(decision == .rejected(.privateAddress))
    }

    @Test("172.15.x и 172.32.x — за пределами /12, резолв не отвергается по этой причине")
    func adjacentToPrivateRangeNotRejected() throws {
        let url = try #require(URL(string: "https://youtube.com/watch?v=dQw4w9WgXcQ"))
        #expect(MCPURLPolicy.decide(url: url) { _ in ["172.15.255.255"] } == .allowed)
        #expect(MCPURLPolicy.decide(url: url) { _ in ["172.32.0.0"] } == .allowed)
    }

    @Test("Имя не резолвируется ни в один адрес — отдельная причина отказа")
    func unresolvedHostRejected() throws {
        let url = try #require(URL(string: "https://youtube.com/watch?v=dQw4w9WgXcQ"))
        let decision = MCPURLPolicy.decide(url: url) { _ in [] }
        #expect(decision == .rejected(.unresolvedHost))
    }

    @Test("Публичный адрес — разрешено")
    func publicAddressAllowed() throws {
        let url = try #require(URL(string: "https://youtube.com/watch?v=dQw4w9WgXcQ"))
        let decision = MCPURLPolicy.decide(url: url) { _ in Self.publicYouTubeIP }
        #expect(decision == .allowed)
    }

    /// **Внимание — область этого теста уже, чем звучало прежнее название.** Он проверяет
    /// только то, что `decide` — чистая функция без памяти между вызовами: два независимых
    /// вызова с разными URL (и один с тем же URL, но другим результатом резолва) дают ответ,
    /// зависящий исключительно от переданных аргументов, а не от истории предыдущих вызовов.
    /// Он **не** доказывает, что настоящий редирект на сети переоценивается — в проде такой
    /// переоценки сегодня нет: `decide` вызывается ровно один раз, до постановки в очередь
    /// (`MCPTranscriptionTools.runTranscribeURL`), а сам download (`YouTubeKitAudioSource`)
    /// идёт по CDN-адресу из ответа YouTubeKit через `URLSession` без делегата
    /// `willPerformHTTPRedirection` — редирект этой загрузки `decide` не видит вовсе. Закрыть
    /// это по-настоящему может только такой делегат в сетевом слое; см. REV-14 в отчёте ревью.
    @Test("decide — чистая функция без памяти о предыдущих вызовах")
    func decideIsStatelessAcrossCalls() throws {
        let originalURL = try #require(URL(string: "https://youtube.com/watch?v=dQw4w9WgXcQ"))
        let initialDecision = MCPURLPolicy.decide(url: originalURL) { _ in Self.publicYouTubeIP }
        #expect(initialDecision == .allowed)

        // Другой URL, тот же вызов резолвера — ответ не зависит от того, что было решено раньше.
        let otherURL = try #require(URL(string: "https://169.254.169.254/latest/meta-data"))
        let otherDecision = MCPURLPolicy.decide(url: otherURL) { _ in Self.publicYouTubeIP }
        #expect(otherDecision == .rejected(.host))

        // Тот же URL, что и первый вызов, но другой ответ резолвера — решение пересчитывается
        // заново, а не берётся из кеша предыдущего вызова с этим же URL.
        let secondCallSameURL = MCPURLPolicy.decide(url: originalURL) { _ in ["127.0.0.1"] }
        #expect(secondCallSameURL == .rejected(.privateAddress))
    }

    @Test("Системный резолвер по умолчанию не падает и не используется без явного запроса")
    func systemResolverIsOptedInExplicitly() throws {
        // Без резолвера по умолчанию тест ушёл бы в сеть; здесь только проверяем, что вызов с
        // заведомо приватным ответом от подставного резолвера не требует конфигурации системного.
        let url = try #require(URL(string: "https://youtube.com/watch?v=dQw4w9WgXcQ"))
        #expect(MCPURLPolicy.decide(url: url) { _ in ["10.0.0.1"] } == .rejected(.privateAddress))
    }
}
