//
//  YouTubeLinkLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты `YouTubeLinkLogic` (R23 частично, AC20 частично) — чистый разбор строки/URL без сети,
/// поэтому фикстуры это просто текст, а не реальные ссылки на существующие видео.
@Suite("Разбор пользовательской ссылки YouTube (YouTubeLinkLogic)")
struct YouTubeLinkLogicTests {
    // MARK: - Успешные формы (Done задачи 21)

    @Test(
        "parse(_:) находит videoID во всех перечисленных формах ссылки",
        arguments: [
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://youtu.be/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://youtu.be/dQw4w9WgXcQ?t=30", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/shorts/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLxyz&index=3", "dQw4w9WgXcQ")
        ]
    )
    func parsesVideoIDFromKnownLinkForms(input: String, expectedID: String) {
        #expect(YouTubeLinkLogic.parse(input) == .video(id: expectedID))
    }

    /// То же самое, но со случайными пробелами по краям — частая случайность при вставке ссылки
    /// из адресной строки браузера.
    @Test("parse(_:) не спотыкается на пробелах по краям вставленной ссылки")
    func parseTrimsSurroundingWhitespace() {
        #expect(YouTubeLinkLogic.parse("  https://youtu.be/dQw4w9WgXcQ  \n") == .video(id: "dQw4w9WgXcQ"))
    }

    // MARK: - Различимые отказы (Done задачи 21) — каждый со своим текстом

    @Test("parse(_:) отличает плейлист без конкретного видео от видео с параметром плейлиста")
    func parseDistinguishesPlaylistWithoutVideo() {
        let outcome = YouTubeLinkLogic.parse("https://www.youtube.com/playlist?list=PLxyz123")
        #expect(outcome == .playlistWithoutVideo)
        #expect(outcome.message != nil)
    }

    @Test("parse(_:) отличает ссылку не на YouTube от плейлиста и от мусора")
    func parseDistinguishesNonYouTubeLink() {
        let outcome = YouTubeLinkLogic.parse("https://vimeo.com/123456789")
        #expect(outcome == .notYouTubeLink)
        #expect(outcome.message != nil)
    }

    @Test("parse(_:) отличает мусорную строку от плейлиста и от ссылки не на YouTube")
    func parseDistinguishesUnrecognizedInput() {
        let outcome = YouTubeLinkLogic.parse("asdkjhasdkjh")
        #expect(outcome == .unrecognized)
        #expect(outcome.message != nil)
    }

    @Test("parse(_:) на YouTube-хосте без видео и без плейлиста тоже даёт .unrecognized")
    func parseHandlesYouTubeHostWithoutVideoOrPlaylist(
    ) {
        #expect(YouTubeLinkLogic.parse("https://www.youtube.com/") == .unrecognized)
        #expect(YouTubeLinkLogic.parse("https://www.youtube.com/channel/UCabcdefghijklmno") == .unrecognized)
    }

    /// Ключевое требование Done: три разных проблемы дают три разных текста, а не один общий
    /// «ссылка не подходит» — прямая проверка анти-паттерна, которого быть не должно.
    @Test("три исхода отказа дают три разных текста, а не один общий")
    func failureOutcomesHaveDistinctMessages() throws {
        let playlist = try #require(YouTubeLinkLogic.parse("https://www.youtube.com/playlist?list=PLxyz").message)
        let notYouTube = try #require(YouTubeLinkLogic.parse("https://vimeo.com/123456789").message)
        let garbage = try #require(YouTubeLinkLogic.parse("asdkjhasdkjh").message)

        #expect(Set([playlist, notYouTube, garbage]).count == 3)
    }

    // MARK: - videoID(from:) — версия для уже готового URL (используется YouTubeKitAudioSource)

    @Test(
        "videoID(from:) достаёт ID из тех же форм, что и parse(_:)",
        arguments: [
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://youtu.be/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/shorts/dQw4w9WgXcQ", "dQw4w9WgXcQ")
        ]
    )
    func videoIDFromURLMatchesParse(input: String, expectedID: String) throws {
        let url = try #require(URL(string: input))
        #expect(YouTubeLinkLogic.videoID(from: url) == expectedID)
    }

    @Test("videoID(from:) возвращает nil для плейлиста без видео и для не-YouTube ссылки")
    func videoIDFromURLReturnsNilForNonVideoLinks() throws {
        let playlistURL = try #require(URL(string: "https://www.youtube.com/playlist?list=PLxyz"))
        let vimeoURL = try #require(URL(string: "https://vimeo.com/123456789"))
        #expect(YouTubeLinkLogic.videoID(from: playlistURL) == nil)
        #expect(YouTubeLinkLogic.videoID(from: vimeoURL) == nil)
    }
}
