//
//  RecordingStore.swift
//  Kekoso
//

import Foundation

/// Ошибки хранилища записей созвонов.
nonisolated enum RecordingStoreError: Error, Equatable {
    /// Каталог Application Support недоступен — писать записи некуда.
    case baseDirectoryUnavailable
}

/// Хранилище записей созвонов.
///
/// Протоколом наружу — по правилу проекта: раздел и координатор знают только контракт, а
/// конкретная реализация встречается им в единственной точке сборки (`AppEnvironment`).
nonisolated protocol RecordingStoring: AnyObject, Sendable {
    /// Готовит папку под новую запись и возвращает её URL. Вызывается **до** начала записи:
    /// звук пишется прямо в эту папку по ходу созвона.
    func prepareFolder(for id: UUID) throws -> URL

    /// Путь дорожки внутри папки записи. Знать его снаружи нужно и захвату (куда писать), и
    /// очереди распознавания (что читать), и экспорту (что показать в Finder).
    func trackURL(for id: UUID, track: RecordingTrack) -> URL

    /// Путь очищенной от эха копии дорожки — она лежит рядом с исходной и распознаётся вместо
    /// неё, когда чистка удалась. Исходная дорожка при этом остаётся нетронутой: человек записывал
    /// разговор, а не его обработку, и слушать он должен то, что было на самом деле.
    func cleanedTrackURL(for id: UUID, track: RecordingTrack) -> URL

    /// Сохраняет описание записи, перезаписывая прежнее.
    func save(_ recording: CallRecording) throws

    /// Читает все записи, свежие первыми.
    func readAll() throws -> [CallRecording]
    func read(id: UUID) throws -> CallRecording?

    /// Удаляет запись целиком — вместе с аудиодорожками.
    func delete(id: UUID) throws
}

/// Записи созвонов на диске: папка на запись, внутри — две дорожки и описание.
///
/// **Папка, а не строка в общем файле** (в отличие от `FileTranscriptStore` с его JSONL):
/// у записи созвона есть тело — два аудиофайла, которые живут ровно столько же, сколько
/// описание, и удаляются вместе с ним. Класть их рядом и удалять папкой — единственный способ
/// не оставить осиротевшее аудио на диске, когда описание удалено, и наоборот. Побочная выгода:
/// повреждение описания одной записи физически не может задеть остальные — они в других файлах.
///
/// Формат описания — `record.json` внутри папки. Обход папок пропускает нечитаемые описания
/// (то же правило, что `FileTranscriptStore.readAll`): одна битая запись не должна прятать от
/// человека все остальные.
nonisolated final class RecordingStore: RecordingStoring, HistoryPruning {
    /// `nonisolated(unsafe)` — по той же причине, что в `FileTranscriptStore`: `FileManager` не
    /// `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    private nonisolated(unsafe) let fileManager: FileManager

    /// Корневой каталог всех записей.
    let rootURL: URL

    /// Имя файла описания внутри папки записи.
    private static let descriptorName = "record.json"

    /// Создаёт хранилище с путём по умолчанию:
    /// `~/Library/Application Support/app.kekoso.Kekoso/Recordings/`.
    init(fileManager: FileManager = .default) throws {
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            throw RecordingStoreError.baseDirectoryUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        self.fileManager = fileManager
        self.rootURL = appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    /// Создаёт хранилище с явно заданным корнем (для тестов на временном каталоге).
    init(rootURL: URL, fileManager: FileManager = .default) {
        self.rootURL = rootURL
        self.fileManager = fileManager
    }

    // MARK: - RecordingStoring

    func prepareFolder(for id: UUID) throws -> URL {
        let folder = folderURL(for: id)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func trackURL(for id: UUID, track: RecordingTrack) -> URL {
        // По расширению AVAudioFile выбирает контейнер. ADTS не требует финального индекса.
        // Старые M4A не переименовываем и не перекодируем при повторной расшифровке.
        let base = folderURL(for: id).appendingPathComponent(track.rawValue, isDirectory: false)
        let stream = base.appendingPathExtension("aac")
        if fileManager.fileExists(atPath: stream.path) { return stream }
        let legacy = base.appendingPathExtension("m4a")
        return fileManager.fileExists(atPath: legacy.path) ? legacy : stream
    }

    func cleanedTrackURL(for id: UUID, track: RecordingTrack) -> URL {
        folderURL(for: id).appendingPathComponent("\(track.rawValue)-clean.m4a", isDirectory: false)
    }

    func save(_ recording: CallRecording) throws {
        let folder = try prepareFolder(for: recording.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(recording)

        // Запись через временный файл и атомарную замену: описание переписывается на каждом
        // шаге прогресса распознавания, и обрыв ровно в этот момент оставил бы обрезанный
        // JSON — то есть потерянную запись при живых аудиодорожках рядом.
        let descriptor = folder.appendingPathComponent(Self.descriptorName)
        try data.write(to: descriptor, options: .atomic)
        if recording.state == .recording {
            let handle = try FileHandle(forWritingTo: descriptor)
            defer { try? handle.close() }
            try handle.synchronize()
        }
    }

    func read(id: UUID) throws -> CallRecording? {
        let file = folderURL(for: id).appendingPathComponent(Self.descriptorName)
        guard fileManager.fileExists(atPath: file.path) else {
            return interruptedRecording(in: folderURL(for: id))
        }
        return try JSONDecoder().decode(CallRecording.self, from: Data(contentsOf: file))
    }

    func readAll() throws -> [CallRecording] {
        guard fileManager.fileExists(atPath: rootURL.path) else { return [] }

        let folders = try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        let recordings = folders.compactMap { folder -> CallRecording? in
            let descriptor = folder.appendingPathComponent(Self.descriptorName)
            guard let data = try? Data(contentsOf: descriptor) else {
                // Процесс мог завершиться между созданием дорожки и первой записью JSON.
                // Существующее, но недоступное описание перезаписывать нельзя.
                guard !fileManager.fileExists(atPath: descriptor.path) else { return nil }
                return interruptedRecording(in: folder)
            }
            // Нечитаемое описание пропускается молча: битая одна запись не должна прятать
            // остальные. Бросить здесь означало бы показать человеку пустой раздел вместо
            // девяти живых записей и одной испорченной.
            return try? JSONDecoder().decode(CallRecording.self, from: data)
        }

        return recordings.sorted { $0.startedAt > $1.startedAt }
    }

    func delete(id: UUID) throws {
        let folder = folderURL(for: id)
        guard fileManager.fileExists(atPath: folder.path) else { return }
        try fileManager.removeItem(at: folder)
    }

    // MARK: - HistoryPruning

    /// Удаляет записи старше отсечки — тем же механизмом срока хранения, что история диктовки
    /// и расшифровки файлов (человек задаёт его один раз в разделе Application).
    ///
    /// Записи, которые **сейчас в работе**, не удаляются никогда, каким бы старым ни был их
    /// `startedAt`: идущая запись созвона может пережить отсечку (созвон длиннее суток —
    /// экзотика, но распознавание после суточной паузы приложения — нет), и удалить папку
    /// из-под пишущего в неё захвата означало бы потерять разговор целиком.
    @discardableResult
    func removeRecords(olderThan cutoff: Date) throws -> Int {
        let stale = try readAll().filter { $0.startedAt < cutoff && !$0.state.isInProgress }
        for recording in stale {
            try delete(id: recording.id)
        }
        return stale.count
    }

    // MARK: - Private

    private func interruptedRecording(in folder: URL) -> CallRecording? {
        guard let id = UUID(uuidString: folder.lastPathComponent),
              id.uuidString == folder.lastPathComponent,
              let info = try? folder.resourceValues(forKeys: [.creationDateKey, .isSymbolicLinkKey]),
              info.isSymbolicLink == false, let startedAt = info.creationDate else { return nil }
        for track in RecordingTrack.allCases {
            let url = trackURL(for: id, track: track)
            guard url.pathExtension == "aac",
                  let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  attributes.isRegularFile == true, (attributes.fileSize ?? 0) > 7 else { continue }
            return CallRecording(id: id, startedAt: startedAt, duration: 0, state: .recording)
        }
        return nil
    }

    private func folderURL(for id: UUID) -> URL {
        rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
    }
}

nonisolated extension RecordingStoring {
    func read(id: UUID) throws -> CallRecording? {
        try readAll().first { $0.id == id }
    }
}
