//
//  TranscribeServiceLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты `TranscribeServiceLogic.supportedFileURLs` (R1, AC3) — отбора поддерживаемых файлов
/// из пачки, снятой с `NSPasteboard` пункта Services «Transcribe with Kekoso».
///
/// `TranscribeService` сам по себе не тестируется — вокруг `performService(_:userData:error:)`
/// нет ветвлений, которые не были бы уже покрыты здесь (тот же приём, что и у `AppDelegate`,
/// см. её doc-комментарий и `IncomingURLLogicTests`); а регистрацию пункта в системе Services
/// автотестом проверить нельзя (Pitfall 17 — только запуск собранного приложения из
/// `/Applications`).
@Suite("Отбор поддерживаемых файлов из Services (TranscribeServiceLogic)")
struct TranscribeServiceLogicTests {
    private let extensions = ["mp3", "wav", "m4a", "mp4", "mov"]

    @Test("пачка из нескольких поддерживаемых файлов уходит целиком")
    func multipleSupportedFilesAllPass() {
        let urls = [
            URL(fileURLWithPath: "/Users/sample/Downloads/interview.mp3"),
            URL(fileURLWithPath: "/Users/sample/Movies/lecture.mp4"),
            URL(fileURLWithPath: "/Users/sample/Downloads/podcast.wav")
        ]

        let result = TranscribeServiceLogic.supportedFileURLs(from: urls, extensions: extensions)

        #expect(result == urls)
    }

    @Test("неподдерживаемый файл отсеивается, а поддерживаемые рядом с ним — нет")
    func unsupportedFileIsFilteredOutOfMixedBatch() {
        let supported = URL(fileURLWithPath: "/Users/sample/Downloads/interview.mp3")
        let unsupported = URL(fileURLWithPath: "/Users/sample/Downloads/notes.mkv")

        let result = TranscribeServiceLogic.supportedFileURLs(from: [supported, unsupported], extensions: extensions)

        #expect(result == [supported])
    }

    @Test("пачка из одних неподдерживаемых файлов даёт пустой результат")
    func batchOfOnlyUnsupportedFilesIsEmpty() {
        let urls = [
            URL(fileURLWithPath: "/Users/sample/Downloads/notes.mkv"),
            URL(fileURLWithPath: "/Users/sample/Downloads/clip.webm")
        ]

        let result = TranscribeServiceLogic.supportedFileURLs(from: urls, extensions: extensions)

        #expect(result.isEmpty)
    }

    @Test("порядок выделения в Finder сохраняется")
    func preservesSelectionOrder() {
        let first = URL(fileURLWithPath: "/Users/sample/Downloads/b.wav")
        let second = URL(fileURLWithPath: "/Users/sample/Downloads/a.mp3")

        let result = TranscribeServiceLogic.supportedFileURLs(from: [first, second], extensions: extensions)

        #expect(result == [first, second])
    }

    @Test("пустая пачка даёт пустой результат без падения")
    func emptyBatchProducesEmptyResult() {
        let result = TranscribeServiceLogic.supportedFileURLs(from: [], extensions: extensions)

        #expect(result.isEmpty)
    }

    @Test("расширение сравнивается регистронезависимо, как и в TranscribeViewLogic")
    func extensionComparisonIsCaseInsensitive() {
        let url = URL(fileURLWithPath: "/Users/sample/Downloads/INTERVIEW.MP3")

        let result = TranscribeServiceLogic.supportedFileURLs(from: [url], extensions: extensions)

        #expect(result == [url])
    }

    @Test("список форматов по умолчанию берётся из SupportedMediaTypes, а не задаётся заново")
    func defaultExtensionsComeFromSupportedMediaTypes() {
        let url = URL(fileURLWithPath: "/Users/sample/Downloads/track.m4a")

        let result = TranscribeServiceLogic.supportedFileURLs(from: [url])

        #expect(result == [url])
    }
}
