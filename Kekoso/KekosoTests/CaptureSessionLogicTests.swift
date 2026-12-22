//
//  CaptureSessionLogicTests.swift
//  KekosoTests
//

import AVFoundation
import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики сессии захвата (`CaptureSessionLogic`) — настройки `AVCaptureAudioDataOutput`,
/// разбор чередующегося буфера на каналы, валидация формата. Живой `AVCaptureSession` и микрофон
/// здесь не участвуют — бэкенд на их основе пишет другая задача волны.
@Suite("Сессия захвата (CaptureSessionLogic)")
struct CaptureSessionLogicTests {
    // MARK: - audioSettings()

    @Test("audioSettings задаёт Float32 PCM на целевой частоте дискретизации")
    func audioSettingsDescribesFloat32PCMAtTargetSampleRate() {
        let settings = CaptureSessionLogic.audioSettings()

        #expect(settings[AVFormatIDKey] as? UInt32 == kAudioFormatLinearPCM)
        #expect(settings[AVLinearPCMBitDepthKey] as? Int == 32)
        #expect(settings[AVLinearPCMIsFloatKey] as? Bool == true)
        #expect(settings[AVLinearPCMIsBigEndianKey] as? Bool == false)
        #expect(settings[AVSampleRateKey] as? Double == AudioCaptureLogic.targetSampleRate)
    }

    @Test("audioSettings не задаёт число каналов — устройство должно отдать нативное число")
    func audioSettingsOmitsChannelCount() {
        // ПОЧЕМУ: детерминированный замер AVAudioConverter на stereo→mono даёт
        // L=1.0,R=0.0 → 1.0 и L=0.0,R=1.0 → 0.0 — конвертер берёт только левый канал, а не
        // сводит их. Запросить у стереоустройства моно значит рискнуть тишиной, если микрофон
        // физически подключён в правый канал. Поэтому ключа числа каналов быть не должно —
        // просим нативный формат и сводим сами уже протестированным AudioCaptureLogic.downmixToMono.
        let settings = CaptureSessionLogic.audioSettings()

        #expect(settings[AVNumberOfChannelsKey] == nil)
    }

    // MARK: - deinterleave(_:channelCount:)

    @Test("deinterleave разбирает чередующийся стерео-буфер на два канала")
    func deinterleaveSplitsStereoBuffer() {
        let left: [Float] = [1.0, 0.5, -1.0, 0.0]
        let right: [Float] = [-1.0, 0.5, 1.0, 0.0]
        let interleaved = zip(left, right).flatMap { [$0, $1] }

        let channels = CaptureSessionLogic.deinterleave(interleaved, channelCount: 2)

        #expect(channels == [left, right])
    }

    @Test("deinterleave — обратная операция к чередованию для произвольного числа каналов")
    func deinterleaveIsInverseOfInterleavingForArbitraryChannelCount() {
        let channelCount = 4
        let original: [[Float]] = [
            [1.0, 2.0, 3.0],
            [10.0, 20.0, 30.0],
            [100.0, 200.0, 300.0],
            [1000.0, 2000.0, 3000.0]
        ]
        var interleaved: [Float] = []
        for frame in 0..<3 {
            for channel in 0..<channelCount {
                interleaved.append(original[channel][frame])
            }
        }

        let result = CaptureSessionLogic.deinterleave(interleaved, channelCount: channelCount)

        #expect(result == original)
    }

    @Test("deinterleave при одном канале возвращает исходный буфер как единственный канал")
    func deinterleaveWithSingleChannelReturnsOriginalBuffer() {
        let mono: [Float] = [0.1, 0.2, 0.3]

        let channels = CaptureSessionLogic.deinterleave(mono, channelCount: 1)

        #expect(channels == [mono])
    }

    @Test("deinterleave отбрасывает хвост, не кратный числу каналов, не падая")
    func deinterleaveDropsIncompleteTrailingFrameWithoutCrashing() {
        // 7 сэмплов на 2 канала — последний сэмпл не образует полного кадра и должен быть
        // отброшен, а не приводить к падению или выходу за границы массива.
        let interleaved: [Float] = [1, 2, 3, 4, 5, 6, 7]

        let channels = CaptureSessionLogic.deinterleave(interleaved, channelCount: 2)

        #expect(channels == [[1, 3, 5], [2, 4, 6]])
    }

    @Test("deinterleave пустого буфера отдаёт пустые каналы")
    func deinterleaveOfEmptyBufferReturnsEmptyChannels() {
        let channels = CaptureSessionLogic.deinterleave([], channelCount: 2)

        #expect(channels == [[], []])
    }

    @Test("deinterleave с нулевым числом каналов отдаёт пустой массив каналов")
    func deinterleaveWithZeroChannelCountReturnsEmptyArray() {
        let channels = CaptureSessionLogic.deinterleave([1, 2, 3], channelCount: 0)

        #expect(channels.isEmpty)
    }

    // MARK: - downmixInterleavedToMono(_:channelCount:)
    //
    // Слитый проход «разобрать на каналы и усреднить» — то, что делает делегат захвата на
    // каждом буфере (~95 раз в секунду). Отдельные `deinterleave` + `downmixToMono` остаются
    // как читаемая спецификация и как эталон в тесте эквивалентности ниже.

    @Test("слитый даунмикс усредняет чередующееся стерео")
    func interleavedDownmixAveragesStereo() {
        let interleaved: [Float] = [1.0, -1.0, 0.5, 0.5, -1.0, 1.0, 0.0, 0.0]

        let mono = CaptureSessionLogic.downmixInterleavedToMono(interleaved, channelCount: 2)

        #expect(mono == [0.0, 0.5, 0.0, 0.0])
    }

    @Test("слитый даунмикс совпадает с deinterleave + downmixToMono на несимметричных каналах")
    func interleavedDownmixMatchesTwoStepPipeline() {
        // Оракул — прежний двухшаговый путь: слияние проходов не имеет права поменять ни одного
        // сэмпла. Каналы намеренно разные по амплитуде: на реализации, берущей только первый
        // канал, совпадения не будет.
        let channelCount = 3
        let original: [[Float]] = [
            [0.0, 0.25, -0.5, 1.0],
            [1.0, -0.75, 0.5, -1.0],
            [-0.5, 0.5, 0.125, 0.0]
        ]
        var interleaved: [Float] = []
        for frame in 0..<4 {
            for channel in 0..<channelCount {
                interleaved.append(original[channel][frame])
            }
        }

        let expected = AudioCaptureLogic.downmixToMono(
            channels: CaptureSessionLogic.deinterleave(interleaved, channelCount: channelCount)
        )

        #expect(CaptureSessionLogic.downmixInterleavedToMono(interleaved, channelCount: channelCount) == expected)
    }

    @Test("слитый даунмикс на моно отдаёт исходный буфер без изменений")
    func interleavedDownmixOfMonoReturnsSourceBuffer() {
        let mono: [Float] = [0.1, -0.2, 0.3]

        #expect(CaptureSessionLogic.downmixInterleavedToMono(mono, channelCount: 1) == mono)
    }

    @Test("слитый даунмикс отбрасывает хвост, не кратный числу каналов, не падая")
    func interleavedDownmixDropsIncompleteTrailingFrame() {
        // 5 сэмплов на 2 канала: последний не образует полного кадра. Чтение за границей
        // массива здесь означало бы падение процесса на живом буфере переменной длины.
        let interleaved: [Float] = [1, 3, 5, 7, 9]

        #expect(CaptureSessionLogic.downmixInterleavedToMono(interleaved, channelCount: 2) == [2, 6])
    }

    @Test("слитый даунмикс пустого буфера отдаёт пустой результат")
    func interleavedDownmixOfEmptyBufferIsEmpty() {
        #expect(CaptureSessionLogic.downmixInterleavedToMono([], channelCount: 2).isEmpty)
    }

    @Test("слитый даунмикс при нулевом числе каналов отдаёт пустой результат, а не делит на ноль")
    func interleavedDownmixWithZeroChannelCountIsEmpty() {
        #expect(CaptureSessionLogic.downmixInterleavedToMono([1, 2, 3], channelCount: 0).isEmpty)
    }

    // MARK: - startFailureReason(hasInput:hasOutput:)

    @Test("сессия с входом и выходом запускается — причины отказа нет")
    func startFailureReasonIsNilWhenSessionIsComplete() {
        #expect(CaptureSessionLogic.startFailureReason(hasInput: true, hasOutput: true) == nil)
    }

    @Test("сессия без входа не запускается и называет причину")
    func startFailureReasonNamesMissingInput() {
        let reason = CaptureSessionLogic.startFailureReason(hasInput: false, hasOutput: true)

        #expect(reason?.contains("input") == true, "причина отказа обязана называть отсутствующий вход")
    }

    @Test("сессия без выхода не запускается — иначе она стартует и молча не отдаёт ни одного буфера")
    func startFailureReasonNamesMissingOutput() {
        // Это ровно тот тихий отказ, против которого написана проверка входа: сессия без
        // `AVCaptureAudioDataOutput` поднимается штатно, делегата у неё нет, и запись выглядит
        // как молчащий человек.
        let reason = CaptureSessionLogic.startFailureReason(hasInput: true, hasOutput: false)

        #expect(reason?.contains("output") == true, "причина отказа обязана называть отсутствующий выход")
    }

    @Test("при отсутствии и входа, и выхода первой называется причина про вход")
    func startFailureReasonPrefersMissingInput() {
        // Отсутствие входа — куда более частая и понятная человеку причина (нет микрофона,
        // не выдано разрешение), поэтому в сообщении она главнее.
        let reason = CaptureSessionLogic.startFailureReason(hasInput: false, hasOutput: false)

        #expect(reason?.contains("input") == true)
    }

    // MARK: - validate(sampleRate:channelCount:)

    @Test("validate не бросает ошибку на разумных значениях")
    func validateSucceedsForReasonableFormat() throws {
        try CaptureSessionLogic.validate(sampleRate: 48000, channelCount: 2)
    }

    @Test("validate бросает ошибку при нулевой частоте дискретизации")
    func validateThrowsOnZeroSampleRate() {
        #expect(throws: AudioCaptureError.self) {
            try CaptureSessionLogic.validate(sampleRate: 0, channelCount: 2)
        }
    }

    @Test("validate бросает ошибку при нулевом числе каналов")
    func validateThrowsOnZeroChannelCount() {
        #expect(throws: AudioCaptureError.self) {
            try CaptureSessionLogic.validate(sampleRate: 48000, channelCount: 0)
        }
    }
}
