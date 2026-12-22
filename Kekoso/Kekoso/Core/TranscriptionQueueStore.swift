//
//  TranscriptionQueueStore.swift
//  Kekoso
//

import Foundation

// MARK: - Персистентность очереди

/// Один язык распознавания в виде кода — единая точка соответствия между `ASRLanguage` и
/// строковыми кодами, которых требуют `FileTranscriptRecord.language`, `PersistedJob.language`
/// и аргумент `language` MCP-инструментов.
///
/// Соответствие перестало быть таблицей, когда `ASRLanguage` стал кодом (см. его
/// doc-комментарий), но точка входа осталась одна: разбор кода обязан **проверять** его по
/// каталогу. Код приходит с диска и от MCP-клиента — то есть от кода, который писали не мы, — и
/// неизвестный язык должен деградировать в автоопределение, а не доехать до движка.
nonisolated enum LanguageCode {
    static func code(for language: ASRLanguage?) -> String? {
        language?.code
    }

    static func language(for code: String?) -> ASRLanguage? {
        ASRLanguageCatalogue.language(forCode: code)
    }
}

/// DTO для персистентности источника задачи — отдельный тип от `JobSource`, а не
/// `Codable`-conformance расширением: `JobSource` объявлен в другом файле (Task 10,
/// `TranscriptionJob.swift`), а автоматический синтез `Codable` для enum с associated values
/// компилятор делает только при объявлении conformance в файле самого типа — расширением
/// в другом файле такой синтез не срабатывает (проверено эмпирически на этой машине 21.08.2026).
nonisolated enum PersistedJobSource: Codable, Equatable {
    case file(path: String)
    case link(url: String)
    case recording(id: String, track: String, path: String)

    init(_ source: JobSource) {
        switch source {
        case .file(let url): self = .file(path: url.path)
        case .link(let url): self = .link(url: url.absoluteString)
        case .recording(let id, let track, let url):
            self = .recording(id: id.uuidString, track: track.rawValue, path: url.path)
        }
    }

    /// `nil`, если сохранённая строка не восстанавливается в `URL` (например, ссылка была
    /// не абсолютной) — на диске такого не бывает при нормальной работе `save`, но `load`
    /// не должен падать на чужом или битом файле.
    func makeSource() -> JobSource? {
        switch self {
        case .file(let path): return .file(URL(fileURLWithPath: path))
        case .link(let url):
            guard let resolved = URL(string: url) else { return nil }
            return .link(resolved)
        case .recording(let id, let track, let path):
            // Незнакомая дорожка или битый идентификатор — задача не восстанавливается, но файл
            // очереди читается дальше: одна испорченная строка не должна стирать остальные.
            guard let uuid = UUID(uuidString: id), let recordingTrack = RecordingTrack(rawValue: track) else {
                return nil
            }
            return .recording(id: uuid, track: recordingTrack, url: URL(fileURLWithPath: path))
        }
    }
}

/// DTO для персистентности состояния задачи — по той же причине, что и `PersistedJobSource`.
nonisolated enum PersistedJobState: Codable, Equatable {
    case waiting
    case preparing(Double)
    case running(Double)
    case done
    case failed(String)
    case cancelled

    init(_ state: JobState) {
        switch state {
        case .waiting: self = .waiting
        case .preparing(let progress): self = .preparing(progress)
        case .running(let progress): self = .running(progress)
        case .done: self = .done
        case .failed(let reason): self = .failed(reason)
        case .cancelled: self = .cancelled
        }
    }

    func makeState() -> JobState {
        switch self {
        case .waiting: return .waiting
        case .preparing(let progress): return .preparing(progress)
        case .running(let progress): return .running(progress)
        case .done: return .done
        case .failed(let reason): return .failed(reason)
        case .cancelled: return .cancelled
        }
    }
}

/// DTO одной задачи очереди на диске.
nonisolated struct PersistedJob: Codable, Equatable {
    let id: UUID
    let source: PersistedJobSource
    let language: String?
    let state: PersistedJobState
    /// Название видео. `Optional` и без значения по умолчанию в JSON — файлы очереди, записанные
    /// до появления поля, читаются как задачи без названия, а не роняют разбор всей очереди.
    let title: String?

    init(job: TranscriptionJob) {
        id = job.id
        source = PersistedJobSource(job.source)
        language = LanguageCode.code(for: job.language)
        state = PersistedJobState(job.state)
        title = job.title
    }

    /// `nil`, если запись повреждена настолько, что источник не восстанавливается
    /// (см. `PersistedJobSource.makeSource()`) — такая запись пропускается при загрузке,
    /// а не роняет чтение всей очереди (тот же приём устойчивости, что и в `FileTranscriptStore`).
    func makeJob() -> TranscriptionJob? {
        guard let resolvedSource = source.makeSource() else { return nil }
        return TranscriptionJob(
            id: id,
            source: resolvedSource,
            language: LanguageCode.language(for: language),
            state: state.makeState(),
            title: title
        )
    }
}

/// Узкая поверхность хранения состояния очереди, видимая наружу — по образцу
/// `FileTranscriptStoring`. Конкретный формат на диске остаётся деталью `TranscriptionQueueStore`.
protocol TranscriptionQueueStoring: Sendable {
    /// Читает сохранённые задачи. Пустой список — и когда очередь пуста, и когда файла ещё нет,
    /// и когда файл не разобрался: в отличие от `FileTranscriptStore.readAll`, потеря состояния
    /// очереди не теряет данные пользователя (сами расшифровки лежат в своём хранилище) —
    /// худший исход при сбое чтения здесь это заново собрать очередь, а не молча потерять
    /// готовую расшифровку, поэтому различать «пусто» и «повреждено» здесь не обязательно.
    func load() -> [TranscriptionJob]

    /// Перезаписывает состояние очереди целиком. Best-effort: сбой записи (например, диск полон)
    /// не должен ронять обработку текущей задачи — при следующей успешной записи файл на диске
    /// снова станет согласован с памятью.
    func save(_ jobs: [TranscriptionJob])
}

/// Каталог Application Support недоступен — та же ситуация, что и у `FileTranscriptStoreError`
/// (`.baseDirectoryUnavailable`), но отдельный тип: `TranscriptionQueueStore` не должен нести
/// зависимость от типа ошибок чужого хранилища ради одного совпадающего по смыслу случая.
nonisolated enum TranscriptionQueueStoreError: Error, Equatable {
    case baseDirectoryUnavailable
}

/// Хранилище состояния очереди на диске — по образцу `FileTranscriptStore` (JSON в
/// Application Support), но не append-only: задачи меняются на месте (прогресс, отмена,
/// завершение), поэтому при каждом сохранении файл перезаписывается целиком, а не дописывается.
/// Запись через `Data.write(options: .atomic)` (тот же приём, что и в `TranscriptHistory`) —
/// аварийное завершение процесса посреди записи оставляет либо старое, либо новое содержимое
/// файла целиком, никогда не половину JSON.
nonisolated struct TranscriptionQueueStore: TranscriptionQueueStoring {
    let fileURL: URL
    /// `nonisolated(unsafe)` — по той же причине, что и у `ModelStorage.fileManager`:
    /// `FileManager` не `Sendable`, но `.default` потокобезопасен, а делегат не выставляется.
    private nonisolated(unsafe) let fileManager: FileManager

    /// Путь по умолчанию:
    /// `~/Library/Application Support/app.kekoso.Kekoso/transcription-queue.json`.
    init(fileManager: FileManager = .default) throws {
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            throw TranscriptionQueueStoreError.baseDirectoryUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "app.kekoso.Kekoso"
        self.fileManager = fileManager
        self.fileURL = appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("transcription-queue.json", isDirectory: false)
    }

    /// Путь задан явно (для тестов на временном каталоге).
    init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    func load() -> [TranscriptionJob] {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let persisted = try? JSONDecoder().decode([PersistedJob].self, from: data)
        else {
            return []
        }
        return persisted.compactMap { $0.makeJob() }
    }

    func save(_ jobs: [TranscriptionJob]) {
        guard let data = try? JSONEncoder().encode(jobs.map(PersistedJob.init(job:))) else { return }

        let directory = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try? data.write(to: fileURL, options: .atomic)
    }
}
