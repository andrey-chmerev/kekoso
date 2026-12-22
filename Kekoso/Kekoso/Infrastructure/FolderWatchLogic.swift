//
//  FolderWatchLogic.swift
//  Kekoso
//

import Foundation

/// Чистая логика наблюдателя за папкой (R24 частично, R26): что считать временным именем,
/// когда файл дописан и как схлопывать дубликаты событий одной файловой операции.
///
/// В macOS нет API «файл дописан» — FSEvents сообщает о создании раньше, чем запись
/// завершилась, и может прислать несколько событий на одну операцию (research.md Pitfall 19).
/// Вся эта логика вынесена сюда отдельно от `FolderWatcher` по тому же принципу, что и
/// `AudioDeviceWatcherLogic` рядом с `AudioDeviceWatcher`: настоящий FSEventStream в юнит-тесте
/// не воспроизвести, но решения по уже прочитанным с диска фактам (имя, размер) — можно, без
/// единого обращения к файловой системе.
nonisolated enum FolderWatchLogic {

    // MARK: - Временные имена

    /// Расширения, которыми загрузчики (Safari, Chrome, curl и т. п.) помечают файл на время
    /// закачки — сам факт такого расширения означает «ещё пишется», без обращения к размеру.
    static let temporaryExtensions: Set<String> = ["part", "crdownload", "download"]

    /// Временное ли имя. Файлы с точки в начале (`.DS_Store`, недописанные rsync-копии) и
    /// загрузочные суффиксы отсеиваются раньше любых проверок размера: они не становятся
    /// кандидатом в очередь, даже если их размер устоялся.
    static func isTemporaryName(_ filename: String) -> Bool {
        if filename.hasPrefix(".") {
            return true
        }
        let ext = (filename as NSString).pathExtension.lowercased()
        return !ext.isEmpty && temporaryExtensions.contains(ext)
    }

    // MARK: - Отбор по формату

    /// Годится ли имя файла для распознавания — тот же быстрый фильтр по расширению, что и у
    /// drop-зоны (`TranscribeViewLogic.isSupported`), и по тому же списку `SupportedMediaTypes`:
    /// второй список форматов рядом с существующим не заводится.
    ///
    /// Наблюдателю этот фильтр нужнее, чем drop-зоне. Папку человек выбирает целиком, и в ней
    /// лежит всё подряд — скриншоты, архивы, картинки; без фильтра каждый такой файл уходил бы
    /// в очередь и возвращался строкой «This file format is not supported», превращая список
    /// задач в перечень мусора из папки. Отказ по формату имеет смысл только там, где файл
    /// принёс человек: он выбрал этот файл и ждёт ответа. Файл, которого никто не приносил,
    /// молча пропускается.
    static func isSupportedMedia(
        _ filename: String,
        extensions: [String] = SupportedMediaTypes.extensions
    ) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return extensions.contains(ext)
    }

    // MARK: - Дедупликация событий одного колбэка

    /// FSEvents может перечислить один и тот же путь несколько раз в одном вызове колбэка —
    /// схлопывает такие повторы, сохраняя порядок первого появления.
    static func deduplicatedPaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    // MARK: - Стабилизация размера

    /// Сколько проверок размера подряд должны дать одно и то же число, чтобы файл считался
    /// дописанным. Не фиксированная пауза «подождём и решим, что готово» (анти-паттерн проекта) —
    /// три совпадения подряд через `pollInterval` отличают «дописался и лежит» от паузы между
    /// двумя порциями записи, которую одна-единственная проверка не отличила бы от готового файла.
    static let requiredStableChecks = 3

    /// Интервал между проверками размера отслеживаемого файла.
    static let pollInterval: TimeInterval = 0.5

    /// Прогресс стабилизации размера одного файла.
    struct SizeTrack: Equatable {
        let lastSize: UInt64
        let stableChecks: Int
    }

    /// Итог одной проверки размера.
    enum StabilizationOutcome: Equatable {
        /// Размер ещё меняется или устоялся недостаточно долго — новое состояние для следующей
        /// проверки.
        case stillWriting(SizeTrack)
        /// Размер не менялся `requiredStableChecks` проверок подряд — файл дописан.
        case stabilized
    }

    /// Один шаг стабилизации. `previous == nil` — файл замечен впервые, его размер становится
    /// первой точкой отсчёта; размер, совпавший с прошлым разом, увеличивает счётчик, любой
    /// другой сбрасывает его на единицу — досрочное совпадение до того, как запись на самом деле
    /// закончилась, не копит фальшивую серию.
    static func pollSize(_ size: UInt64, previous: SizeTrack?) -> StabilizationOutcome {
        guard let previous, previous.lastSize == size else {
            return .stillWriting(SizeTrack(lastSize: size, stableChecks: 1))
        }
        let stableChecks = previous.stableChecks + 1
        if stableChecks >= requiredStableChecks {
            return .stabilized
        }
        return .stillWriting(SizeTrack(lastSize: size, stableChecks: stableChecks))
    }

    // MARK: - Решение по одному пути

    /// Что наблюдатель делает с конкретным путём между проверками.
    enum PathState: Equatable {
        case tracking(SizeTrack)
        /// Файл уже поставлен в очередь этой операцией — повторные события/проверки того же
        /// пути до его исчезновения с диска не должны поставить его снова (R26: «дубликаты
        /// событий на одну операцию схлопываются»).
        case queued
    }

    /// Итог одной проверки: что делать наблюдателю и как обновить состояние пути.
    enum Decision: Equatable {
        case ignore
        case keepTracking(PathState)
        case enqueue(PathState)
    }

    /// Единая точка решения по одному пути на каждое событие FSEvents или тик опроса: отсев
    /// временного имени и чужого формата — раньше любых проверок размера, дальше —
    /// стабилизация, дальше — защита от повторной постановки уже поставленного файла.
    ///
    /// - Parameters:
    ///   - filename: имя файла (последний компонент пути), не полный путь — временные суффиксы
    ///     проверяются по имени.
    ///   - size: текущий размер файла на диске.
    ///   - state: состояние наблюдения за этим путём на момент прошлой проверки; `nil`, если
    ///     путь замечен впервые.
    ///   - supportedExtensions: список форматов, которые наблюдатель берёт в работу; всё
    ///     остальное молча пропускается (см. `isSupportedMedia`).
    static func decide(
        filename: String,
        size: UInt64,
        state: PathState?,
        supportedExtensions: [String] = SupportedMediaTypes.extensions
    ) -> Decision {
        guard !isTemporaryName(filename) else {
            return .ignore
        }
        guard isSupportedMedia(filename, extensions: supportedExtensions) else {
            return .ignore
        }
        guard state != .queued else {
            return .ignore
        }

        let previousTrack: SizeTrack?
        if case .tracking(let track) = state {
            previousTrack = track
        } else {
            previousTrack = nil
        }

        switch pollSize(size, previous: previousTrack) {
        case .stillWriting(let track):
            return .keepTracking(.tracking(track))
        case .stabilized:
            return .enqueue(.queued)
        }
    }

    // MARK: - Обработанные файлы (переживают перезапуск, R27, AC25)

    /// Идентификатор обработанного файла для сравнения после перезапуска приложения. Путь один
    /// не годится: файл с тем же именем, пересохранённый заново поверх старого (другое
    /// содержимое — другой размер), обязан обработаться снова, а не тихо пропасть из очереди
    /// как «уже виденный». Размер берётся тот самый, на котором `decide(...)` уже признал файл
    /// дописанным — второй раз файл ради этого не читается.
    struct ProcessedFileID: Hashable, Codable {
        let path: String
        let size: UInt64
    }

    /// Сколько последних обработанных файлов помнит список, прежде чем начинает забывать самые
    /// старые (FIFO). Без предела список рос бы бессрочно на постоянно используемой папке
    /// (подкасты, загрузки) — годы работы копили бы в `UserDefaults` десятки тысяч записей.
    /// Файл, ушедший за этот предел, почти наверняка давно покинул папку (перемещён, удалён,
    /// обработан) — забыть про него безопасно.
    static let processedFileHistoryLimit = 2000

    /// Обработан ли файл раньше — то, ради чего список вообще хранится (R27, AC25).
    static func isProcessed(_ id: ProcessedFileID, in history: [ProcessedFileID]) -> Bool {
        history.contains(id)
    }

    /// Добавляет идентификатор в список обработанных: повтор того же `id` не плодит дубликат
    /// (сдвигается в конец, как самый свежий), а список выше `processedFileHistoryLimit`
    /// обрезается с головы — самые старые записи уходят первыми.
    static func recordProcessed(_ id: ProcessedFileID, in history: [ProcessedFileID]) -> [ProcessedFileID] {
        var updated = history.filter { $0 != id }
        updated.append(id)
        if updated.count > processedFileHistoryLimit {
            updated.removeFirst(updated.count - processedFileHistoryLimit)
        }
        return updated
    }

    // MARK: - Состояние настройки папки (R24, R25)

    /// Состояние папки-наблюдателя, как его видят настройки. Не один `nil` на «папка не
    /// выбрана» и «папка выбрана, но недоступна» — в этом проекте такая склейка уже приводила
    /// к дыре в выручке (анти-паттерн проекта), а тут разница ровно та, что важна человеку:
    /// «нечего включать» и «то, что я включил, сейчас не работает» — разные действия и разный
    /// текст.
    enum WatchedFolderState: Equatable {
        /// Папка не назначена — ни разу не выбиралась или была отключена.
        case notConfigured
        /// Папка назначена и доступна на диске прямо сейчас.
        case available(URL)
        /// Папка назначена, но недоступна прямо сейчас (диск отключён, папка удалена/переименована).
        case unavailable(URL)
    }

    /// Собирает состояние по сохранённому пути и внешнему факту достижимости. Сама проверка
    /// диска сюда не входит («без единого обращения к файловой системе», см. doc-комментарий
    /// типа) — `isReachable` вызывающая сторона получает через `FileManager` сама, тем же
    /// разделением, что держит `FolderWatcher` вокруг этой логики.
    static func watchedFolderState(path: String?, isReachable: Bool) -> WatchedFolderState {
        guard let path else { return .notConfigured }
        let url = URL(fileURLWithPath: path)
        return isReachable ? .available(url) : .unavailable(url)
    }
}
