//
//  YouTubeStreamLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты выбора аудиопотока и подписи строки-ссылки (`YouTubeStreamLogic`).
@Suite("Поток и название видео (YouTubeStreamLogic)")
struct YouTubeStreamLogicTests {
    @Test("при обоих доступных дорожках берётся 139 — втрое меньше байт при том же результате")
    func prefersLowBitrateAudio() {
        let chosen = YouTubeStreamLogic.firstAvailableITag { [139, 140, 251].contains($0) }

        #expect(chosen == 139)
    }

    @Test("без 139 берётся 140, а не отказ — экономия трафика не стоит несделанной работы")
    func fallsBackToHigherBitrate() {
        let chosen = YouTubeStreamLogic.firstAvailableITag { $0 == 140 }

        #expect(chosen == 140)
    }

    @Test("ни одной знакомой дорожки — nil, вызывающий отличит это от сетевого отказа")
    func noPreferredStreamGivesNil() {
        #expect(YouTubeStreamLogic.firstAvailableITag { $0 == 251 } == nil)
        #expect(YouTubeStreamLogic.firstAvailableITag { _ in false } == nil)
    }

    @Test("строка подписывается названием видео, когда оно известно")
    func titleIsUsedWhenKnown() throws {
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        #expect(YouTubeStreamLogic.title("Лекция про Swift", fallbackLink: link) == "Лекция про Swift")
    }

    @Test("без названия и с пустым названием остаётся ссылка — строку надо чем-то опознавать")
    func linkIsUsedWithoutTitle() throws {
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        #expect(YouTubeStreamLogic.title(nil, fallbackLink: link) == link.absoluteString)
        // YouTubeKit отдаёт пустую строку, а не nil, когда названия в ответе не оказалось.
        #expect(YouTubeStreamLogic.title("", fallbackLink: link) == link.absoluteString)
        #expect(YouTubeStreamLogic.title("   ", fallbackLink: link) == link.absoluteString)
    }
}

/// Тесты подписи строки и кнопки копирования ссылки на уровне вью-логики.
@Suite("Подпись строки очереди (TranscribeViewLogic)")
struct TranscribeRowNameTests {
    @Test("у ссылки с названием строка подписана названием, без названия — ссылкой")
    func linkRowUsesTitleWhenAvailable() throws {
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))
        let named = TranscriptionJob(source: .link(link), title: "Разбор Liquid Glass")
        let unnamed = TranscriptionJob(source: .link(link))

        #expect(TranscribeViewLogic.displayName(for: named) == "Разбор Liquid Glass")
        #expect(TranscribeViewLogic.displayName(for: unnamed) == link.absoluteString)
    }

    @Test("у файла подпись — имя файла, название его не подменяет")
    func fileRowKeepsFileName() {
        let job = TranscriptionJob(
            source: .file(URL(fileURLWithPath: "/tmp/lecture.mp3")),
            title: "чужое название"
        )

        #expect(TranscribeViewLogic.displayName(for: job) == "lecture.mp3")
    }

    @Test("кнопка копирования есть только у ссылки")
    func onlyLinksExposeCopyableLink() throws {
        let link = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ"))

        #expect(TranscribeViewLogic.copyableLink(for: .link(link)) == link)
        #expect(TranscribeViewLogic.copyableLink(for: .file(URL(fileURLWithPath: "/tmp/a.mp3"))) == nil)
    }
}
