//
//  SampleBufferRelayTests.swift
//  KekosoTests
//

import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import Kekoso

/// Тесты приёмника сэмплов: разбор `CMSampleBuffer` в плоский массив Float32 и учёт одного
/// буфера в состоянии сессии.
///
/// Живое устройство здесь не нужно и не используется: `CMSampleBuffer` с аудио собирается
/// вручную (`CMAudioFormatDescriptionCreate` + `CMBlockBufferCreateWithMemoryBlock` +
/// `CMSampleBufferCreate`) — ровно той формы, какую отдаёт `AVCaptureAudioDataOutput` с
/// настройками из `CaptureSessionLogic.audioSettings()`: чередующийся Float32 PCM, один буфер
/// на кадр. Это самый опасный код аудио-слоя (Pitfall 6 — use-after-free на `blockBuffer`,
/// Pitfall 7 — переменная длина буфера), и до сих пор он не был покрыт ничем.
@Suite("Приёмник сэмплов (SampleBufferRelay / CaptureBufferState)")
struct SampleBufferRelayTests {
    // MARK: - Сборка тестового CMSampleBuffer

    /// Собирает `CMSampleBuffer` с чередующимися Float32-сэмплами. `channelCount` попадает в
    /// ASBD, `samples` — в память блока целиком, как есть.
    private func makeAudioSampleBuffer(samples: [Float], channelCount: Int) -> CMSampleBuffer? {
        let bytesPerFrame = UInt32(MemoryLayout<Float>.size * channelCount)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: AudioCaptureLogic.targetSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channelCount),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        let formatStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let formatDescription else { return nil }
        guard let blockBuffer = makeBlockBuffer(samples: samples) else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(AudioCaptureLogic.targetSampleRate)),
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        var sampleSizes = [Int(bytesPerFrame)]
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: samples.count / channelCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: samples.isEmpty ? 0 : 1,
            sampleSizeArray: &sampleSizes,
            sampleBufferOut: &sampleBuffer
        )
        return status == noErr ? sampleBuffer : nil
    }

    private func makeBlockBuffer(samples: [Float]) -> CMBlockBuffer? {
        let byteCount = samples.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?

        guard byteCount > 0 else {
            let status = CMBlockBufferCreateEmpty(
                allocator: kCFAllocatorDefault,
                capacity: 0,
                flags: 0,
                blockBufferOut: &blockBuffer
            )
            return status == noErr ? blockBuffer : nil
        }

        let allocationStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard allocationStatus == noErr, let blockBuffer else { return nil }

        let copyStatus = samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        return copyStatus == noErr ? blockBuffer : nil
    }

    // MARK: - extractInterleavedSamples

    @Test("разбор стереобуфера отдаёт чередующиеся сэмплы в исходном порядке и значениях")
    func extractsInterleavedStereoSamples() throws {
        let interleaved: [Float] = [0.25, -0.25, 0.5, -0.5, 1.0, -1.0]
        let buffer = try #require(makeAudioSampleBuffer(samples: interleaved, channelCount: 2))

        let extracted = SampleBufferRelay.extractInterleavedSamples(from: buffer)

        // Значения, а не только «не nil»: перепутанный порядок каналов или смещение на байт
        // дают точно такое же количество сэмплов и совершенно другой звук.
        #expect(extracted == interleaved)
    }

    @Test("разбор моно-буфера отдаёт ровно те же сэмплы")
    func extractsMonoSamples() throws {
        let mono: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5]
        let buffer = try #require(makeAudioSampleBuffer(samples: mono, channelCount: 1))

        #expect(SampleBufferRelay.extractInterleavedSamples(from: buffer) == mono)
    }

    @Test("длина буфера считается по факту, а не берётся константой (Pitfall 7)")
    func extractsBuffersOfDifferentLengths() throws {
        // На живом железе длина плавает от буфера к буферу (165–171 сэмпл замерено), и любая
        // константа здесь означала бы либо обрезанный звук, либо чтение за границей блока.
        for frameCount in [1, 165, 171, 512] {
            let interleaved = (0..<(frameCount * 2)).map { Float($0) / 1000 }
            let buffer = try #require(makeAudioSampleBuffer(samples: interleaved, channelCount: 2))

            let extracted = SampleBufferRelay.extractInterleavedSamples(from: buffer)

            #expect(extracted?.count == frameCount * 2)
            #expect(extracted == interleaved)
        }
    }

    @Test("буфер нулевой длины не даёт ни сэмплов, ни падения")
    func extractsNothingFromEmptyBuffer() throws {
        let buffer = try #require(makeAudioSampleBuffer(samples: [], channelCount: 2))

        #expect(SampleBufferRelay.extractInterleavedSamples(from: buffer) == nil)
    }

    @Test("число сэмплов не кратно числу каналов — отдаются все, обрезает уже даунмикс")
    func extractsAllSamplesWhenCountIsNotMultipleOfChannelCount() throws {
        // Буфер объявлен моно, а разбирать его дальше будут как стерео (так выглядит хвост
        // сессии на устройстве, сменившем формат): разбор обязан отдать ровно то, что лежит в
        // памяти, — решение об отбрасывании неполного кадра принимает `downmixInterleavedToMono`.
        let odd: [Float] = [1, 2, 3, 4, 5]
        let buffer = try #require(makeAudioSampleBuffer(samples: odd, channelCount: 1))

        let extracted = try #require(SampleBufferRelay.extractInterleavedSamples(from: buffer))

        #expect(extracted == odd)
        #expect(CaptureSessionLogic.downmixInterleavedToMono(extracted, channelCount: 2) == [1.5, 3.5])
    }

    // MARK: - Приём буферов остановленной сессии (REV-26)

    @Test("буфер, пришедший после остановки доставки, не попадает в запись")
    func bufferArrivingAfterSuspendIsDropped() {
        // Гонка, ради которой это существует: делегат работает на своей очереди и может
        // дописать буфер уже остановленной сессии в буфер следующей — голова новой записи с
        // хвостом предыдущей.
        let state = CaptureBufferState()
        state.suspendDelivery()

        let observation = state.record([0.5, 0.5])

        #expect(!observation.wasAccepted)
        #expect(!observation.isFirstBuffer, "отброшенный буфер не имеет права съесть признак первого")
        #expect(!observation.becameLive, "иначе панель прыгнет в запись до первого настоящего буфера")
        #expect(state.takeSamples().isEmpty)
        #expect(state.currentLevel() == 0)
    }

    @Test("после возобновления доставки буферы снова принимаются")
    func bufferIsAcceptedAfterResume() {
        let state = CaptureBufferState()
        state.suspendDelivery()
        _ = state.record([0.5, 0.5])
        state.resumeDelivery()

        let observation = state.record([0.25, -0.25])

        #expect(observation.wasAccepted)
        #expect(observation.isFirstBuffer)
        #expect(state.takeSamples() == [0.25, -0.25], "в записи не должно остаться сэмплов до возобновления")
    }

    @Test("негодный формат остановленной сессии не всплывает в следующей")
    func unusableFormatIsNotReportedWhileDeliveryIsSuspended() {
        let state = CaptureBufferState()
        state.suspendDelivery()

        #expect(!state.observeUnusableFormat())
    }

    // MARK: - Учёт одного буфера одним заходом под блокировкой (REV-33)

    @Test("первый буфер сессии помечается первым ровно один раз")
    func firstBufferIsReportedOnce() {
        let state = CaptureBufferState()

        #expect(state.record([0, 0]).isFirstBuffer)
        #expect(!state.record([0, 0]).isFirstBuffer)
    }

    @Test("живой сигнал отмечается на первом ненулевом сэмпле и больше не повторяется")
    func liveSignalIsReportedOnce() {
        let state = CaptureBufferState()

        #expect(!state.record([0, 0]).becameLive, "поток цифровых нулей живым сигналом не считается")
        #expect(state.record([0, 0.3]).becameLive)
        #expect(!state.record([0.9]).becameLive)
    }

    @Test("учёт буфера копит сэмплы и обновляет пиковый уровень")
    func recordAccumulatesSamplesAndUpdatesLevel() {
        let state = CaptureBufferState()

        _ = state.record([0.1, -0.2])
        _ = state.record([0.4, -0.8])

        #expect(state.currentLevel() == 0.8, "уровень берётся с последнего буфера, а не за всю сессию")
        #expect(state.takeSamples() == [0.1, -0.2, 0.4, -0.8])
    }

    @Test("пустой буфер считается пришедшим, но ничего не дописывает")
    func emptyBufferCountsAsArrivedWithoutAppending() {
        // «Буферы идут, но в них нули» и «буферов нет вовсе» — разные диагнозы, и пустой
        // буфер относится к первому: тэп жив.
        let state = CaptureBufferState()

        let observation = state.record([])

        #expect(observation.wasAccepted)
        #expect(observation.isFirstBuffer)
        #expect(state.takeSamples().isEmpty)
    }
}
