//
//  OutputKeepAlive.swift
//  Kekoso
//

import AVFoundation
import Foundation
import os

/// Чистая часть «поддержания жизни» вывода: какой сигнал играть.
///
/// Отдельно от движка, потому что это единственное здесь, что можно проверить без звуковой
/// карты: форма и громкость сигнала, который обязан быть неслышимым и при этом ненулевым.
nonisolated enum OutputKeepAliveLogic {
    /// Амплитуда сигнала — −80 дБ.
    ///
    /// Ровно настолько, чтобы поток не был цифровым нулём. Проверено полем 2026-08-30: тап
    /// одинаково просыпается от −80 дБ, от −40 дБ и от ультразвука (0,10 с во всех трёх
    /// случаях), поэтому взято самое тихое из работающего — его не слышно ни на каком
    /// устройстве и ни при какой громкости.
    static let amplitude: Float = 0.0001

    /// Частота — обычный килогерц, а не ультразвук.
    ///
    /// Ультразвук работает не хуже, но у него две беды: его слышат молодые уши и его по-разному
    /// режут кодеки Bluetooth. Килогерц на −80 дБ не слышен физически, а не по договорённости.
    static let frequency: Double = 1000

    /// Сэмплы одного зацикливаемого периода сигнала.
    static func samples(frameCount: Int, sampleRate: Double) -> [Float] {
        guard frameCount > 0, sampleRate > 0 else { return [] }
        let step = 2 * Double.pi * frequency / sampleRate
        return (0..<frameCount).map { amplitude * Float(sin(Double($0) * step)) }
    }
}

/// Неслышимый сигнал на устройство вывода, пока идёт запись созвона.
///
/// **Зачем это вообще нужно.** Process tap не отдаёт ни одного буфера, пока на устройстве вывода
/// не заиграет звук, — а микрофон записи сидит в том же агрегате и молчит вместе с ним. Снаружи
/// это выглядело как «запись начинается через минуту»: полем 2026-08-30 первый сэмпл пришёл через
/// 65 секунд после нажатия, и всё сказанное за это время потерялось.
///
/// Измерено на живом железе, три опыта подряд:
///
/// | что | когда пришёл первый буфер |
/// |---|---|
/// | агрегат **без** тапа (только микрофон) | 0,05 с |
/// | агрегат **с** тапом, тишина в системе | не пришёл за 20 с |
/// | агрегат с тапом, звук на второй секунде | 2,40 с — ровно когда заиграло |
///
/// Гарнитура тут ни при чём: та же гарнитура через обычную микрофонную сессию отдаёт первый кадр
/// за 0,21 секунды. Ждёт именно тап.
///
/// **Почему это не попадает в запись.** Тап создаётся с исключением собственного процесса
/// (`CATapDescription(stereoGlobalTapButExcludeProcesses:)`) — ради того, чтобы в созвон не
/// попадали звуковые сигналы диктовки. Наш сигнал исключается тем же правилом: он будит тап, но
/// в записи его нет.
///
/// **Почему играет всю запись, а не только в начале.** Разбуженный тап продолжает отдавать
/// буферы и после снятия сигнала (проверено: 470 буферов за пять секунд тишины). Но пауза в
/// разговоре — это та же тишина на выводе, что и в начале, и цена ошибки несимметрична: лишний
/// неслышимый тон стоит долей процента процессора, а уснувший посреди созвона тап уносит и
/// системную дорожку, и микрофон вместе с ней.
nonisolated final class OutputKeepAlive: @unchecked Sendable {
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "call-recording")

    /// Движок и узел живут под замком: заводит их очередь жизненного цикла записи, а
    /// останавливать может и она же, и пересборка агрегата при смене устройства вывода.
    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var engine: AVAudioEngine?
        var player: AVAudioPlayerNode?
    }

    /// Начинает играть. Повторный вызов при уже играющем сигнале ничего не делает.
    func start() {
        state.withLock { state in
            guard state.engine == nil else { return }

            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)

            let format = engine.mainMixerNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                logger.error("keepAlive: нулевой формат вывода")
                return
            }
            engine.connect(player, to: engine.mainMixerNode, format: format)

            // Секунда сигнала, поставленная на повтор: короче — чаще будим планировщик, длиннее
            // — больше памяти впустую.
            let frameCount = Int(format.sampleRate)
            let samples = OutputKeepAliveLogic.samples(frameCount: frameCount, sampleRate: format.sampleRate)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frameCount)
            ), !samples.isEmpty else {
                logger.error("keepAlive: буфер не собрался")
                return
            }

            buffer.frameLength = AVAudioFrameCount(frameCount)
            for channel in 0..<Int(format.channelCount) {
                guard let data = buffer.floatChannelData?[channel] else { continue }
                samples.withUnsafeBufferPointer { source in
                    guard let base = source.baseAddress else { return }
                    data.update(from: base, count: frameCount)
                }
            }

            do {
                try engine.start()
            } catch {
                // Не повод рушить запись: без сигнала она по-прежнему пойдёт — просто начнётся
                // тогда, когда в системе что-нибудь заиграет.
                logger.error("Не удалось завести сигнал пробуждения тапа: \(String(describing: error))")
                return
            }
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()

            state.engine = engine
            state.player = player
            logger.notice("keepAlive: сигнал пошёл, \(format.sampleRate) Гц, \(format.channelCount) кан.")
        }
    }

    /// Останавливает сигнал. Повторный вызов безопасен.
    func stop() {
        state.withLock { state in
            state.player?.stop()
            state.engine?.stop()
            state.player = nil
            state.engine = nil
        }
    }

    /// Перезаводит сигнал на текущем устройстве вывода — после того, как человек сменил
    /// наушники: движок остаётся на прежнем устройстве и новое будить перестаёт.
    func restart() {
        stop()
        start()
    }
}
