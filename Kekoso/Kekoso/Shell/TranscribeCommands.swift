//
//  TranscribeCommands.swift
//  Kekoso
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Логика

/// Чистые решения команд раздела `Transcribe` в строке меню (R3): какие пункты активны при каком
/// состоянии очереди, какую именно задачу возьмёт «Cancel Transcription» и какую отдаст
/// «Export as …», и как называется пункт выгрузки для формата.
///
/// Вынесена отдельно от самих `Commands`, потому что `Commands` в SwiftUI не тестируется
/// напрямую — юнит-тест не может открыть настоящий `NSMenu` строки меню и проверить его
/// состояние, тот же приём разведения, что уже применён в `TranscribeViewLogic` и
/// `TranscriptExportLogic`.
///
/// Критерии активности и выбор задачи повторяют то, чем уже руководствуется строка очереди
/// раздела (`TranscribeViewLogic.isCancellable`/`.isExportable`) — тот же набор правил, а не
/// второй параллельный.
///
/// `nonisolated`: чистые функции без побочных эффектов, тот же приём, что у `TranscribeViewLogic`.
nonisolated enum TranscribeCommandsLogic {
    /// Активна ли команда «Cancel Transcription» — истинно, когда в очереди есть хотя бы одна
    /// задача на активной фазе (ожидает, готовится или распознаётся).
    static func isCancelEnabled(jobs: [TranscriptionJob]) -> Bool {
        cancellableJob(in: jobs) != nil
    }

    /// Задача, которую отменит «Cancel Transcription» — первая по порядку постановки активная
    /// задача, тот же порядок, что использует очередь для выбора следующей задачи в работу
    /// (`TranscriptionQueueLogic.nextJob`). `nil`, если отменять нечего — тогда команда неактивна
    /// (см. `isCancelEnabled`).
    static func cancellableJob(in jobs: [TranscriptionJob]) -> TranscriptionJob? {
        jobs.first { TranscribeViewLogic.isCancellable($0.state) }
    }

    /// Активны ли команды «Export as …» — истинно, когда в очереди есть хотя бы одна завершённая
    /// задача, расшифровку которой можно выгрузить.
    static func isExportEnabled(jobs: [TranscriptionJob]) -> Bool {
        exportableJob(in: jobs) != nil
    }

    /// Задача, которую выгрузит «Export as …» — последняя по порядку постановки завершённая
    /// задача: свежий результат нагляднее человеку, чем первый когда-либо законченный. `nil`,
    /// если выгружать нечего.
    static func exportableJob(in jobs: [TranscriptionJob]) -> TranscriptionJob? {
        jobs.last { TranscribeViewLogic.isExportable($0.state) }
    }

    /// Заголовок пункта меню выгрузки — глагол в title case с форматом (R3): например
    /// `Export as TXT`.
    static func exportTitle(for format: TranscriptExportLogic.Format) -> String {
        Localized.text("Export as \(format.rawValue.uppercased())")
    }
}

// MARK: - Команды

/// Команды раздела `Transcribe` в строке меню (R3) — отдельным пунктом меню-бара, а не только
/// кнопками внутри раздела: HIG требует, чтобы любая команда приложения была в строке меню, —
/// там её ищут, и только так она достижима при Full Keyboard Access. Состав постоянный —
/// «Transcribe File…» (⌘O), «Paste Link…», «Export as TXT / SRT / VTT», «Cancel Transcription» —
/// недоступный сейчас пункт остаётся на месте неактивным, а не пропадает из меню.
///
/// `queue`/`transcriptStore` — `nil` по умолчанию, тем же приёмом инъекции, что и у
/// `TranscribeView(queue:transcriptStore:)`/`MainWindowView(transcriptionQueue:)`: сцена остаётся
/// собираемой без живой очереди и живого хранилища расшифровок. Подключение настоящих
/// зависимостей из `AppEnvironment` — работа отдельной задачи по финальной сборке (Task 28); пока
/// они не переданы, «Export as …» и «Cancel Transcription» остаются в меню, но неактивны — то же
/// состояние, которое имел бы раздел с пустой очередью.
///
/// «Paste Link…» активна под `YouTubeAvailability.isEnabled` (R21) — ветка ссылок YouTube
/// собрана (Task 22): по нажатию команда читает `NSPasteboard.general`, разбирает текст тем же
/// `TranscribeViewLogic.linkSubmission`, которым пользуется поле ссылки в `TranscribeView`, и
/// либо ставит ссылку в очередь, либо показывает отказ через `onError` — тот же принцип, что у
/// `TranscribeViewLogic.rejectionMessage`: молчаливое бездействие по нажатию прямо запрещено.
/// Минимальная реализация без диалога ввода — полноценный UI меню-команды не входит в Files
/// задачи 22, см. её отчёт.
struct TranscribeCommands: Commands {
    var queue: TranscriptionQueue?
    var transcriptStore: FileTranscriptStoring?
    var calls: RecordingStoring?

    /// Открывает панель выбора файлов для команды «Transcribe File…». Реализация — снаружи
    /// (`KekosoApp`), тем же каналом постановки внешних файлов в очередь, что «Открыть с
    /// помощью» в Finder (`AppEnvironment.handleOpenedURLs`), а не второй, параллельный панели
    /// `TranscribeView.chooseFiles()`.
    var chooseFiles: () -> Void = {}

    /// Текст ошибки выгрузки/отмены — тот же общий канал, что уже несёт `AppState.lastError`
    /// по всему приложению, а не отдельное всплывающее окно только для команд меню.
    var onError: (String) -> Void = { _ in }

    var body: some Commands {
        CommandMenu("Transcribe") {
            Button("Transcribe File…") { chooseFiles() }
                .keyboardShortcut("o", modifiers: .command)

            Button("Paste Link…") { pasteLink() }
                .disabled(!YouTubeAvailability.isEnabled)

            Divider()

            ForEach(TranscriptExportLogic.Format.allCases) { format in
                Button(TranscribeCommandsLogic.exportTitle(for: format)) {
                    Task { await exportTranscript(format: format) }
                }
                .disabled(!TranscribeCommandsLogic.isExportEnabled(jobs: queue?.jobs ?? []))
            }

            Divider()

            Button("Cancel Transcription") { cancelTranscription() }
                .disabled(!TranscribeCommandsLogic.isCancelEnabled(jobs: queue?.jobs ?? []))
        }
    }

    // MARK: - Действия

    /// Читает буфер обмена вместо открытия отдельного диалога (минимальная реализация, см.
    /// doc-комментарий `TranscribeCommands`) — команда меню называется «Paste», поведение с ней
    /// согласовано буквально.
    private func pasteLink() {
        guard YouTubeAvailability.isEnabled else { return }
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        switch TranscribeViewLogic.linkSubmission(for: text) {
        case .accepted(let url):
            queue?.enqueue(.link(url))
        case .rejected(let message):
            onError(message)
        }
    }

    private func cancelTranscription() {
        guard let job = TranscribeCommandsLogic.cancellableJob(in: queue?.jobs ?? []) else { return }
        queue?.cancel(job.id)
    }

    /// Выгружает последнюю завершённую задачу — тот же путь, что меню строки очереди
    /// (`TranscribeView.exportTranscript(of:format:)`): найти запись в хранилище, показать
    /// `NSSavePanel`, записать текст. Молчаливого отказа не бывает (тот же принцип, что у
    /// `TranscribeView`): отсутствие хранилища или сбой чтения/записи уходят в `onError`, а не
    /// теряются.
    private func exportTranscript(format: TranscriptExportLogic.Format) async {
        guard let job = TranscribeCommandsLogic.exportableJob(in: queue?.jobs ?? []) else { return }
        guard let transcriptStore else {
            onError(Localized.text("Transcript storage is not available."))
            return
        }

        let found: FileTranscriptRecord?
        do {
            found = try await TranscriptExportLogic.load(job.source, store: transcriptStore, calls: calls)
        } catch {
            onError(Localized.text("Couldn’t read saved transcripts: \(error.localizedDescription)"))
            return
        }

        guard let record = found else {
            let name = TranscribeViewLogic.displayName(for: job.source)
            onError(Localized.text("No saved transcript found for “\(name)” yet."))
            return
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = TranscriptExportLogic.defaultFileName(for: job.source, format: format)
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let text = TranscriptExportLogic.text(for: record, format: format)
        do {
            try text.write(to: url, atomically: true, encoding: String.Encoding.utf8)
        } catch {
            onError(Localized.text("Couldn’t save the file: \(error.localizedDescription)"))
        }
    }
}
