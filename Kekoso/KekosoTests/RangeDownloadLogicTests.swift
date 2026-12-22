//
//  RangeDownloadLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты арифметики загрузки кусками (`RangeDownloadLogic`). Сам троттлинг `googlevideo`
/// автотестом не воспроизвести, но всё, что вокруг него, — заголовок диапазона, разбор
/// `Content-Range`, прогресс и условие остановки — обязано быть однозначным: ошибка здесь
/// либо обрежет файл на середине, либо зациклит загрузку.
@Suite("Загрузка кусками (RangeDownloadLogic)")
struct RangeDownloadLogicTests {
    @Test("заголовок диапазона включает обе границы")
    func rangeHeaderIsInclusive() {
        #expect(RangeDownloadLogic.rangeHeader(offset: 0, chunkSize: 1024) == "bytes=0-1023")
        #expect(RangeDownloadLogic.rangeHeader(offset: 1024, chunkSize: 1024) == "bytes=1024-2047")
    }

    @Test("полный размер читается из Content-Range")
    func totalBytesParsedFromContentRange() {
        #expect(RangeDownloadLogic.totalBytes(fromContentRange: "bytes 0-5242879/14400000") == 14_400_000)
        #expect(RangeDownloadLogic.totalBytes(fromContentRange: "bytes 5242880-10485759/14400000") == 14_400_000)
    }

    @Test("неизвестный или неразборчивый размер даёт nil, а не выдуманное число")
    func totalBytesIsNilWhenUnknown() {
        #expect(RangeDownloadLogic.totalBytes(fromContentRange: "bytes 0-1023/*") == nil)
        #expect(RangeDownloadLogic.totalBytes(fromContentRange: "мусор") == nil)
    }

    @Test("прогресс считается от полного размера и не переваливает за единицу")
    func progressIsBoundedFraction() {
        #expect(RangeDownloadLogic.progress(downloaded: 0, total: 100) == 0)
        #expect(RangeDownloadLogic.progress(downloaded: 25, total: 100) == 0.25)
        // Сервер может отдать чуть больше запрошенного куска — полоса на этом не обязана
        // уезжать за край.
        #expect(RangeDownloadLogic.progress(downloaded: 120, total: 100) == 1)
    }

    @Test("без известного размера прогресса нет — полоса не врёт выдуманным знаменателем")
    func progressIsNilWithoutTotal() {
        #expect(RangeDownloadLogic.progress(downloaded: 500, total: nil) == nil)
        #expect(RangeDownloadLogic.progress(downloaded: 500, total: 0) == nil)
    }

    @Test("загрузка кончается по достижению полного размера")
    func completesWhenAllBytesArrived() {
        #expect(RangeDownloadLogic.isComplete(downloaded: 100, total: 100, lastChunkWasEmpty: false))
        #expect(!RangeDownloadLogic.isComplete(downloaded: 99, total: 100, lastChunkWasEmpty: false))
    }

    @Test("пустой кусок останавливает цикл даже при неизвестном размере")
    func emptyChunkStopsTheLoop() {
        // Иначе цикл крутился бы вечно, запрашивая диапазон за концом файла.
        #expect(RangeDownloadLogic.isComplete(downloaded: 500, total: nil, lastChunkWasEmpty: true))
        #expect(!RangeDownloadLogic.isComplete(downloaded: 500, total: nil, lastChunkWasEmpty: false))
    }

    @Test("кусок повторяется до исчерпания попыток, а не бесконечно")
    func retriesAreBounded() {
        #expect(RangeDownloadLogic.shouldRetry(attempt: 1, maxAttempts: 4))
        #expect(RangeDownloadLogic.shouldRetry(attempt: 3, maxAttempts: 4))
        #expect(!RangeDownloadLogic.shouldRetry(attempt: 4, maxAttempts: 4))
        #expect(!RangeDownloadLogic.shouldRetry(attempt: 5, maxAttempts: 4))
    }

    @Test("пауза между попытками растёт, но остаётся в пределах пары секунд")
    func retryDelayGrows() {
        #expect(RangeDownloadLogic.retryDelay(attempt: 1) == .milliseconds(500))
        #expect(RangeDownloadLogic.retryDelay(attempt: 2) == .seconds(1))
        #expect(RangeDownloadLogic.retryDelay(attempt: 3) == .seconds(2))
        // За паузой стоит живой человек, смотрящий на полосу: даже последняя попытка не
        // должна уходить в десятки секунд.
        #expect(RangeDownloadLogic.retryDelay(attempt: 4) <= .seconds(4))
    }

    @Test("скорость считается в килобайтах в секунду")
    func throughputIsKilobytesPerSecond() throws {
        let speed = try #require(RangeDownloadLogic.throughputKBps(bytes: 1024 * 100, duration: .seconds(2)))

        #expect(abs(speed - 50) < 0.001)
        #expect(RangeDownloadLogic.throughputKBps(bytes: 1024, duration: .zero) == nil)
    }
}
