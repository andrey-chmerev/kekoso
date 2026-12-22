//
//  RangeDownloadLogic.swift
//  Kekoso
//

import Foundation

/// Чистая арифметика загрузки кусками по HTTP Range: какой диапазон просить следующим, сколько
/// всего байт обещает сервер и какая получилась скорость.
///
/// Зачем куски вообще. `googlevideo` режет скорость одиночного последовательного запроса
/// примерно до скорости воспроизведения: замер на живом видео дал 31 КБ/с, то есть пятнадцать
/// минут звука качались бы восемь минут при быстром канале. На запрос с `Range` того же файла
/// ограничение не действует — по этой же причине кусками качает yt-dlp. Размер куска взят
/// оттуда же.
///
/// Отдельно от сетевого кода, чтобы разбор `Content-Range` и подсчёт прогресса проверялись
/// тестами без сети — тот же приём, что у остальной логики решений в проекте.
nonisolated enum RangeDownloadLogic {
    /// Размер куска. 5 МБ — середина между «слишком много запросов» и «кусок сам успевает
    /// попасть под троттлинг»; yt-dlp по умолчанию берёт 10 МБ, но у нас файлы мельче (аудио
    /// без видео), и на коротком видео крупный кусок съедает весь смысл прогресса.
    static let chunkSize = 5 * 1024 * 1024

    /// Значение заголовка `Range` для куска, начинающегося со смещения `offset`.
    /// Диапазон включительный с обеих сторон — так его определяет HTTP.
    static func rangeHeader(offset: Int, chunkSize: Int = chunkSize) -> String {
        "bytes=\(offset)-\(offset + chunkSize - 1)"
    }

    /// Полный размер файла из заголовка `Content-Range` вида `bytes 0-5242879/14400000`.
    /// `nil`, если размер неизвестен (`*`) или заголовок не той формы — тогда качаем, пока
    /// сервер отдаёт, и прогресс показать не можем.
    static func totalBytes(fromContentRange header: String) -> Int? {
        guard let slash = header.lastIndex(of: "/") else { return nil }
        let tail = header[header.index(after: slash)...]
        return Int(tail)
    }

    /// Доля выполнения, `0...1`. `nil`, пока неизвестен полный размер: полоса, ползущая по
    /// выдуманному знаменателю, врёт заметнее, чем полоса, стоящая на месте.
    static func progress(downloaded: Int, total: Int?) -> Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(downloaded) / Double(total))
    }

    /// Всё ли скачано. Без известного размера ответ даёт только пустой кусок — сервер
    /// перестал отдавать данные, значит файл кончился.
    static func isComplete(downloaded: Int, total: Int?, lastChunkWasEmpty: Bool) -> Bool {
        if lastChunkWasEmpty { return true }
        guard let total else { return false }
        return downloaded >= total
    }

    /// Сколько раз пробовать один и тот же кусок. Обрыв соединения на длинной загрузке —
    /// штатная ситуация, а не отказ: `googlevideo` регулярно роняет соединение посреди куска
    /// (`NSURLErrorNetworkConnectionLost`, замер показал обрыв на 925 байтах из 2,7 МБ).
    /// Без повтора один такой обрыв убивал бы всю задачу, хотя перезапросить нужно ровно один
    /// кусок — уже записанное на диск остаётся годным.
    static let maxAttemptsPerChunk = 4

    /// Пауза перед повтором: 0,5 с, 1 с, 2 с. Растущая, а не постоянная — если сервер сейчас
    /// не в духе, частые повторы делают только хуже; и не длиннее, потому что за паузой стоит
    /// живой человек, который смотрит на полосу.
    static func retryDelay(attempt: Int) -> Duration {
        .milliseconds(500 * (1 << max(0, attempt - 1)))
    }

    /// Стоит ли повторять кусок после отказа.
    static func shouldRetry(attempt: Int, maxAttempts: Int = maxAttemptsPerChunk) -> Bool {
        attempt < maxAttempts
    }

    /// Скорость в килобайтах в секунду — для строки замера. `nil` при нулевом времени: делить
    /// на ноль и писать в лог бесконечность незачем.
    static func throughputKBps(bytes: Int, duration: Duration) -> Double? {
        let seconds = TranscriptionTimingLogic.seconds(duration)
        guard seconds > 0 else { return nil }
        return Double(bytes) / 1024 / seconds
    }
}
