//
//  RecordingWriteLogic.swift
//  Kekoso
//

import Foundation

/// Как раскладывать то, что пришло из агрегатного устройства.
///
/// Форма буферов у агрегата зависит от того, как Core Audio собрал его потоки, и заранее — без
/// живого железа — она не известна. Возможных ровно две, и код обязан уметь обе, а не гадать:
/// подустройства могут прийти **отдельными буферами** в `AudioBufferList` (тап — один, микрофон —
/// другой) либо **одним буфером** с чередующимися каналами. Ошибиться здесь означает записать
/// тишину или кашу и узнать об этом только от человека.
nonisolated enum RecordingBufferRouting: Equatable {
    /// Каждое подустройство отдало свой буфер. Кто из них кто — решает
    /// `RecordingWriteLogic.bufferIndices`, а не порядок прибытия сам по себе.
    case separateBuffers

    /// Всё пришло одним чередующимся буфером — раскладывать по каналам.
    case interleaved
}

/// Чистые решения записи на диск: как раскладывать буферы и когда останавливаться из-за места.
nonisolated enum RecordingWriteLogic {
    /// Ниже какого остатка на диске продолжать запись нельзя.
    ///
    /// 200 МБ — не про размер самой записи (час созвона в AAC весит около 30 МБ), а про то,
    /// чтобы у системы остался воздух: диск, забитый под ноль, роняет не только нашу запись, но
    /// и всё вокруг, включая закрытие уже записанных файлов.
    static let minimumFreeBytes: Int64 = 200 * 1024 * 1024

    /// Как часто спрашивать свободное место.
    ///
    /// Раз в пятнадцать секунд, а не на каждом буфере: буферов приходит десятки в секунду, и
    /// поход в файловую систему из аудиопотока на каждом из них — верный способ получить дропы
    /// сэмплов вместо защиты от переполнения диска.
    static let freeSpaceCheckInterval: TimeInterval = 15

    /// Выбирает раскладку по тому, сколько буферов реально пришло.
    ///
    /// Один буфер — чередующиеся каналы; два и больше — подустройства пришли раздельно.
    /// Ноль буферов не бывает у живого устройства, но если случится — считаем чередующимся:
    /// разбор пустого буфера даст пустые дорожки, а не падение.
    static func routing(bufferCount: Int) -> RecordingBufferRouting {
        bufferCount >= 2 ? .separateBuffers : .interleaved
    }

    /// Какой буфер какой дорожке принадлежит, когда подустройства пришли раздельно.
    ///
    /// Раньше здесь стояло допущение «первый буфер — тап, второй — микрофон», и оно оказалось
    /// перевёрнутым: агрегат перечисляет входы в порядке своего описания — сначала подустройства
    /// (микрофон), потом тапы. Полем 2026-08-29 это молча поменяло стороны разговора местами.
    ///
    /// Поэтому решение принимается по двум признакам, в порядке убывания надёжности:
    ///
    /// 1. **Число каналов.** Если у микрофона и тапа оно разное (обычный случай: моно-микрофон и
    ///    стерео-вывод), принадлежность буферов однозначна и от порядка не зависит вовсе.
    /// 2. **Порядок описания агрегата** — когда числа каналов совпали и различить нечем.
    ///
    /// - Returns: индексы буферов; `nil` — дорожки в этой записи нет.
    static func bufferIndices(
        bufferChannelCounts: [Int],
        layout: AggregateChannelLayout
    ) -> (system: Int?, microphone: Int?) {
        guard !bufferChannelCounts.isEmpty else { return (nil, nil) }
        // Микрофона нет — единственный источник может быть только системным.
        guard layout.microphoneChannelCount > 0 else { return (0, nil) }
        guard bufferChannelCounts.count >= 2 else { return (0, nil) }

        let microphoneChannels = layout.microphoneChannelCount
        let systemChannels = layout.systemChannelCount
        if microphoneChannels != systemChannels {
            if let system = bufferChannelCounts.firstIndex(of: systemChannels),
               let microphone = bufferChannelCounts.firstIndex(of: microphoneChannels),
               system != microphone {
                return (system, microphone)
            }
        }
        return (system: 1, microphone: 0)
    }

    /// Пора ли спрашивать свободное место.
    static func shouldCheckFreeSpace(elapsedSinceLastCheck: TimeInterval) -> Bool {
        elapsedSinceLastCheck >= freeSpaceCheckInterval
    }

    /// Приводит сэмплы к частоте, с которой открыт файл дорожки.
    ///
    /// Нужно потому, что частота потока за запись **меняется**: агрегат пересобирается на новом
    /// устройстве вывода (человек надел наушники), и новый может работать на другой частоте, а
    /// файл уже открыт и переоткрыть его посреди разговора нельзя — это была бы вторая запись
    /// вместо одной. Без приведения вторая половина созвона легла бы в файл с чужим тактом, то
    /// есть ускоренной или замедленной ровно в отношении частот.
    ///
    /// Интерполяция линейная и намеренно простая: она работает в очереди записи, на каждом
    /// буфере, и случается только в редком случае расхождения частот. Для речи, которая всё
    /// равно уедет в модель ресемплированной в 16 кГц моно, её точности достаточно.
    static func resample(_ samples: [Float], from sourceRate: Double, to targetRate: Double) -> [Float] {
        guard sourceRate > 0, targetRate > 0, sourceRate != targetRate, samples.count > 1 else {
            return samples
        }

        let ratio = targetRate / sourceRate
        let count = Int((Double(samples.count) * ratio).rounded())
        guard count > 0 else { return [] }

        var output = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let position = Double(index) / ratio
            let left = Int(position)
            guard left < samples.count - 1 else {
                output[index] = samples[samples.count - 1]
                continue
            }
            let fraction = Float(position - Double(left))
            output[index] = samples[left] + (samples[left + 1] - samples[left]) * fraction
        }
        return output
    }

    /// Пора ли останавливать запись из-за диска.
    ///
    /// `nil` (место определить не удалось) остановкой **не** считается: неизвестность — не повод
    /// оборвать человеку созвон. Реальное переполнение всё равно проявится ошибкой записи файла,
    /// и тогда остановка произойдёт по ней.
    static func shouldStopForStorage(freeBytes: Int64?) -> Bool {
        guard let freeBytes else { return false }
        return freeBytes < minimumFreeBytes
    }
}
