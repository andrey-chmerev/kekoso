//
//  ProcessTapLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты решений, снятых с живого Core Audio: раскладка каналов агрегатного устройства по
/// дорожкам, проверка формата тапа и решение о пересборке агрегата при смене вывода.
///
/// Именно эти три вещи ломаются молча на чужом железе (research.md `call-recording`, Pitfall 7),
/// поэтому они вынесены из грязного `ProcessTapRecorder` сюда — тестами их можно прогнать на
/// любой конфигурации каналов, а не только на той, что стоит на этой машине.
@Suite("Логика тапа системного звука (ProcessTapLogic)")
struct ProcessTapLogicTests {
    /// Стерео-тап (2 канала) плюс моно-микрофон (1 канал) — самая частая конфигурация.
    private let stereoPlusMono = AggregateChannelLayout(
        systemChannelOffset: 0,
        systemChannelCount: 2,
        microphoneChannelOffset: 2,
        microphoneChannelCount: 1,
        totalChannelCount: 3
    )

    @Test("Формат отвергается только когда записывать действительно нечего")
    func formatValidation() {
        #expect(throws: Never.self) { try ProcessTapLogic.validate(sampleRate: 48000, channelCount: 2) }
        #expect(throws: AudioCaptureError.self) { try ProcessTapLogic.validate(sampleRate: 0, channelCount: 2) }
        #expect(throws: AudioCaptureError.self) { try ProcessTapLogic.validate(sampleRate: 48000, channelCount: 0) }
    }

    @Test("Каналы агрегата раскладываются по дорожкам: система отдельно, микрофон отдельно")
    func splitSeparatesTracks() {
        // Два кадра по три канала: [L, R, mic]
        let interleaved: [Float] = [
            0.2, 0.4, 0.9,
            0.6, 0.8, 0.5
        ]

        let tracks = ProcessTapLogic.split(interleaved: interleaved, layout: stereoPlusMono)

        // Система — среднее L и R по каждому кадру.
        #expect(tracks.system.count == 2)
        #expect(abs(tracks.system[0] - 0.3) < 0.0001)
        #expect(abs(tracks.system[1] - 0.7) < 0.0001)
        // Микрофон — свой канал как есть.
        #expect(tracks.microphone == [0.9, 0.5])
    }

    @Test("Раскладка работает при любом числе каналов в каждой группе")
    func splitHandlesOtherChannelCounts() {
        // Моно-тап и стерео-микрофон: [sys, micL, micR]
        let layout = AggregateChannelLayout(
            systemChannelOffset: 0,
            systemChannelCount: 1,
            microphoneChannelOffset: 1,
            microphoneChannelCount: 2,
            totalChannelCount: 3
        )
        let tracks = ProcessTapLogic.split(interleaved: [1.0, 0.2, 0.6, 0.5, 0.0, 1.0], layout: layout)

        #expect(tracks.system == [1.0, 0.5])
        #expect(abs(tracks.microphone[0] - 0.4) < 0.0001)
        #expect(abs(tracks.microphone[1] - 0.5) < 0.0001)
    }

    @Test("Каналы, которые нас не касаются, в дорожки не попадают")
    func splitIgnoresUnrelatedChannels() {
        // Агрегат отдаёт 4 канала, а нам нужны второй (система) и четвёртый (микрофон).
        let layout = AggregateChannelLayout(
            systemChannelOffset: 1,
            systemChannelCount: 1,
            microphoneChannelOffset: 3,
            microphoneChannelCount: 1,
            totalChannelCount: 4
        )
        let tracks = ProcessTapLogic.split(interleaved: [9.0, 0.5, 9.0, 0.25], layout: layout)

        #expect(tracks.system == [0.5])
        #expect(tracks.microphone == [0.25])
    }

    @Test("Неполный последний кадр отбрасывается, а не читается за границей буфера")
    func splitDropsIncompleteFrame() {
        // Полтора кадра при раскладке в три канала.
        let tracks = ProcessTapLogic.split(interleaved: [0.2, 0.4, 0.9, 0.6], layout: stereoPlusMono)

        #expect(tracks.system.count == 1)
        #expect(tracks.microphone.count == 1)
    }

    @Test("Пустой буфер даёт пустые дорожки, а не падение")
    func splitHandlesEmptyBuffer() {
        let tracks = ProcessTapLogic.split(interleaved: [], layout: stereoPlusMono)

        #expect(tracks.system.isEmpty)
        #expect(tracks.microphone.isEmpty)
    }

    @Test("Отсутствующий микрофон не мешает системной дорожке")
    func splitWorksWithoutMicrophone() {
        let layout = AggregateChannelLayout(
            systemChannelOffset: 0,
            systemChannelCount: 2,
            microphoneChannelOffset: 0,
            microphoneChannelCount: 0,
            totalChannelCount: 2
        )
        let tracks = ProcessTapLogic.split(interleaved: [0.2, 0.4, 0.6, 0.8], layout: layout)

        #expect(tracks.system.count == 2)
        #expect(tracks.microphone.isEmpty)
    }

    @Test("Агрегат пересобирается, когда устройство вывода по умолчанию сменилось")
    func rebuildOnOutputDeviceChange() {
        #expect(ProcessTapLogic.shouldRebuildAggregate(currentOutputUID: "AirPods", aggregateOutputUID: "Speakers"))
        #expect(!ProcessTapLogic.shouldRebuildAggregate(currentOutputUID: "Speakers", aggregateOutputUID: "Speakers"))
    }

    @Test("Неизвестный текущий вывод не считается сменой — вслепую агрегат не пересобирается")
    func unknownOutputDoesNotTriggerRebuild() {
        // Опрос HAL может не ответить в момент переключения устройств; пересобирать рабочий
        // агрегат на основании «не знаю» означало бы рвать живую запись из-за гонки опроса.
        #expect(!ProcessTapLogic.shouldRebuildAggregate(currentOutputUID: nil, aggregateOutputUID: "Speakers"))
    }
}

/// Тесты раскладки каналов и частоты записи — двух решений, которые полем 2026-08-29 оказались
/// неверными одновременно и вместе сделали запись созвона бесполезной.
///
/// Проверять их обязательно здесь: оба зависят от конфигурации железа, которой на CI нет, и
/// ошибка в них не даёт ни падения, ни ошибки — только испорченную запись, о которой узнаёшь от
/// человека.
@Suite("Раскладка каналов и частота записи (ProcessTapLogic)")
struct ProcessTapLayoutTests {
    @Test("Микрофон идёт перед тапом — в том порядке, в каком агрегат перечисляет свои входы")
    func microphoneComesBeforeTap() {
        let layout = ProcessTapLogic.layout(systemChannelCount: 2, microphoneChannelCount: 1)

        #expect(layout.microphoneChannelOffset == 0)
        #expect(layout.microphoneChannelCount == 1)
        #expect(layout.systemChannelOffset == 1)
        #expect(layout.systemChannelCount == 2)
        #expect(layout.totalChannelCount == 3)
    }

    @Test("Без микрофона системные каналы начинаются с нуля")
    func systemStartsAtZeroWithoutMicrophone() {
        let layout = ProcessTapLogic.layout(systemChannelCount: 2, microphoneChannelCount: 0)

        #expect(layout.systemChannelOffset == 0)
        #expect(layout.microphoneChannelCount == 0)
        #expect(layout.totalChannelCount == 2)
    }

    @Test("Разбор буфера по этой раскладке разводит стороны разговора по своим дорожкам")
    func splitFollowsLayout() {
        let layout = ProcessTapLogic.layout(systemChannelCount: 2, microphoneChannelCount: 1)
        // Два кадра: сперва канал микрофона, следом два канала тапа.
        let interleaved: [Float] = [
            1, 0.5, 0.5,
            1, 0.5, 0.5
        ]

        let tracks = ProcessTapLogic.split(interleaved: interleaved, layout: layout)

        #expect(tracks.microphone == [1, 1])
        #expect(tracks.system == [0.5, 0.5])
    }

    @Test("Частота берётся у агрегата, а не у тапа: AirPods отдают 48 кГц на выход и 24 кГц на вход")
    func aggregateRateWinsOverTapRate() {
        #expect(ProcessTapLogic.recordingSampleRate(aggregateRate: 24_000, tapRate: 48_000) == 24_000)
    }

    @Test("Формат тапа остаётся запасным ответом — без частоты писать нечем совсем")
    func tapRateIsTheFallback() {
        #expect(ProcessTapLogic.recordingSampleRate(aggregateRate: nil, tapRate: 48_000) == 48_000)
        #expect(ProcessTapLogic.recordingSampleRate(aggregateRate: 0, tapRate: 44_100) == 44_100)
    }
}
