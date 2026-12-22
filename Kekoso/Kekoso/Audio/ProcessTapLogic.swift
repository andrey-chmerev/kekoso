//
//  ProcessTapLogic.swift
//  Kekoso
//

import Foundation

/// Как каналы агрегатного устройства раскладываются по дорожкам записи.
///
/// Агрегат отдаёт один чередующийся буфер, в котором подряд лежат каналы всех своих
/// подустройств — тапа системного звука и микрофона. Сколько каналов у каждого и с какого
/// смещения они начинаются, известно только в момент сборки агрегата (у тапа формат берётся из
/// `kAudioTapPropertyFormat`, у микрофона — из его собственного формата), поэтому раскладка
/// приходит снаружи значением, а не зашита числами в разборе буфера.
nonisolated struct AggregateChannelLayout: Equatable, Sendable {
    /// С какого канала начинается системный звук и сколько их.
    let systemChannelOffset: Int
    let systemChannelCount: Int

    /// То же для микрофона. Ноль каналов — законное значение: запись без микрофона (человек
    /// пишет только собеседников) или микрофон, отвалившийся посреди созвона.
    let microphoneChannelOffset: Int
    let microphoneChannelCount: Int

    /// Сколько всего каналов в кадре агрегата — не обязательно сумма двух групп: между ними и
    /// после них могут лежать каналы, которые нас не касаются.
    let totalChannelCount: Int
}

/// Чистые решения вокруг захвата системного звука, вынесенные из `ProcessTapRecorder`.
///
/// Правило проекта: всё, что можно решить без живого Core Audio, решается здесь и проверяется
/// тестами. Для этой фичи оно особенно дорого — тап требует подписанной сборки и согласия
/// человека в диалоге TCC (research.md `call-recording`, Pitfall 4), поэтому на CI и на чужой
/// конфигурации каналов проверить грязную часть нечем в принципе.
nonisolated enum ProcessTapLogic {
    /// Проверяет формат, который тап сообщил о себе через `kAudioTapPropertyFormat`.
    ///
    /// Правило одно на весь проект — то же, что применяется к буферам микрофона
    /// (`CaptureSessionLogic.validate`): нулевая частота дискретизации или ноль каналов
    /// означают, что записывать нечего. Продублировать его здесь своими числами значило бы
    /// завести второй источник правды, который однажды разойдётся с первым.
    static func validate(sampleRate: Double, channelCount: Int) throws {
        try CaptureSessionLogic.validate(sampleRate: sampleRate, channelCount: channelCount)
    }

    /// Собирает раскладку каналов агрегата по числу каналов у тапа и у микрофона.
    ///
    /// **Микрофон идёт первым, тап — за ним.** Агрегат перечисляет входные каналы в том порядке,
    /// в каком они перечислены в его описании: сначала подустройства
    /// (`kAudioAggregateDeviceSubDeviceListKey` — микрофон), затем тапы
    /// (`kAudioAggregateDeviceTapListKey`). Здесь до 2026-08-29 стоял обратный порядок, и он
    /// молча менял стороны разговора местами: собственный голос человека попадал в системную
    /// дорожку и подписывался в ленте как «Others», а звук из динамиков — в микрофонную, как
    /// «You». Проверено полем на записи 5D1131DF: системная дорожка содержала голос из
    /// микрофона, микрофонная — звук с YouTube.
    static func layout(systemChannelCount: Int, microphoneChannelCount: Int) -> AggregateChannelLayout {
        AggregateChannelLayout(
            systemChannelOffset: microphoneChannelCount,
            systemChannelCount: systemChannelCount,
            microphoneChannelOffset: 0,
            microphoneChannelCount: microphoneChannelCount,
            totalChannelCount: systemChannelCount + microphoneChannelCount
        )
    }

    /// Частота, с которой писать файлы дорожек.
    ///
    /// Правда — у агрегата, а не у тапа: писать нужно ровно с той частотой, с которой сэмплы
    /// приходят. Формат тапа описывает устройство вывода, и у наушников он расходится со входом
    /// (AirPods: вывод 48 кГц, микрофон 24 кГц). Файл, объявленный на 48 кГц и наполняемый
    /// потоком 24 кГц, звучит ровно вдвое быстрее — речь в нём не распознаётся вовсе.
    ///
    /// Формат тапа остаётся запасным ответом: без частоты писать нечем совсем.
    static func recordingSampleRate(aggregateRate: Double?, tapRate: Double) -> Double {
        guard let aggregateRate, aggregateRate > 0 else { return tapRate }
        return aggregateRate
    }

    /// Раскладывает чередующийся буфер агрегата на две моно-дорожки.
    ///
    /// Каждая группа каналов сводится в моно усреднением (`AudioCaptureLogic.downmixToMono`) —
    /// распознаванию нужен моно-поток, а не стерео-картина, и делать это здесь дешевле, чем
    /// хранить на диске вдвое больше данных.
    ///
    /// - Returns: по массиву сэмплов на дорожку; длина каждого равна числу **полных** кадров в
    ///   буфере.
    static func split(
        interleaved: [Float],
        layout: AggregateChannelLayout
    ) -> (system: [Float], microphone: [Float]) {
        guard layout.totalChannelCount > 0 else { return ([], []) }

        // Неполный последний кадр отбрасывается: агрегат может отдать буфер, обрезанный на
        // границе, и чтение «сколько получится» ушло бы за пределы массива.
        let frameCount = interleaved.count / layout.totalChannelCount
        guard frameCount > 0 else { return ([], []) }

        let system = extract(
            interleaved: interleaved,
            frameCount: frameCount,
            stride: layout.totalChannelCount,
            offset: layout.systemChannelOffset,
            channelCount: layout.systemChannelCount
        )
        let microphone = extract(
            interleaved: interleaved,
            frameCount: frameCount,
            stride: layout.totalChannelCount,
            offset: layout.microphoneChannelOffset,
            channelCount: layout.microphoneChannelCount
        )
        return (system, microphone)
    }

    /// Пора ли пересобирать агрегат: устройство вывода по умолчанию сменилось.
    ///
    /// Тап живёт на конкретном устройстве вывода, и после переключения динамики → наушники
    /// старый агрегат продолжает существовать, но слушает то, чего человек больше не слышит
    /// (research.md Pitfall 7). Единственный правильный ответ — собрать его заново на новом
    /// выводе.
    ///
    /// `nil` в `currentOutputUID` **не** считается сменой: опрос HAL может не ответить ровно в
    /// момент переключения устройств, и пересобирать работающий агрегат на основании «не знаю»
    /// означало бы рвать живую запись из-за гонки опроса.
    static func shouldRebuildAggregate(currentOutputUID: String?, aggregateOutputUID: String?) -> Bool {
        guard let currentOutputUID else { return false }
        return currentOutputUID != aggregateOutputUID
    }

    /// Вынимает одну группу каналов и сводит её в моно.
    private static func extract(
        interleaved: [Float],
        frameCount: Int,
        stride: Int,
        offset: Int,
        channelCount: Int
    ) -> [Float] {
        guard channelCount > 0, offset >= 0, offset + channelCount <= stride else { return [] }

        var mono = [Float](repeating: 0, count: frameCount)
        let scale = 1 / Float(channelCount)
        for frame in 0..<frameCount {
            let base = frame * stride + offset
            var sum: Float = 0
            for channel in 0..<channelCount {
                sum += interleaved[base + channel]
            }
            mono[frame] = sum * scale
        }
        return mono
    }
}
