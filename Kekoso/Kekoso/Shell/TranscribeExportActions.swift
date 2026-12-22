//
//  TranscribeExportActions.swift
//  Kekoso
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Выгрузка и копирование расшифровки строки очереди (R15) — вынесено из `TranscribeView.swift`
/// расширением, а не потому что логика самостоятельна (она читает/пишет `@State` самой вью), а
/// чтобы держать сам файл и тело структуры `TranscribeView` в пределах базового долга swiftlint
/// (500 строк на файл, 300 на тело типа) — тот же приём, что волна 8 уже применила к
/// `TranscriptionQueueStore`/`TranscribeViewLogic` (plan.md, Decision Log).
///
/// `transcriptStore`/`exportMessage` в `TranscribeView` ради этого не `private` — расширение из
/// другого файла не видит `private`-члены исходного объявления.
extension TranscribeView {
    /// Меню выгрузки строки готовой задачи (R15): по формату — панель сохранения, отдельно —
    /// копирование дословного текста в буфер.
    ///
    /// Значком, а не словом «Export»: `square.and.arrow.up` — канонический символ выгрузки в
    /// SF Symbols, он занимает столько же места, сколько крестик рядом, и строка перестаёт
    /// быть набором разноразмерных подписей. Смысл при этом не теряется: у кнопки есть тултип
    /// и accessibility-подпись, а сами пункты меню названы словами.
    func exportMenu(for job: TranscriptionJob) -> some View {
        GlassIconMenuButton(
            systemImage: "square.and.arrow.up",
            entries: TranscriptExportLogic.Format.allCases.map { format in
                .item(title: format.menuTitle) { Task { await exportTranscript(of: job, format: format) } }
            } + [
                .separator,
                .item(title: Localized.text("Copy Text"), systemImage: "document.on.document") {
                    Task { await copyTranscript(of: job) }
                }
            ]
        )
        .accessibilityLabel("Export \(TranscribeViewLogic.displayName(for: job.source))")
        .help("Save the transcript as TXT, SRT, or VTT — or copy the text")
    }

    /// Открывает `NSSavePanel` и пишет текст в выбранном формате. Отказ записи (нет места, нет
    /// прав, диск недоступен) показывается сообщением — `try?` здесь намеренно не используется,
    /// молчаливый отказ прямо запрещён acceptance-критерием задачи.
    func exportTranscript(of job: TranscriptionJob, format: TranscriptExportLogic.Format) async {
        switch await loadRecord(for: job) {
        case .failure(let message):
            exportMessage = message
        case .found(let record):
            let panel = NSSavePanel()
            panel.nameFieldStringValue = TranscriptExportLogic.defaultFileName(for: job.source, format: format)
            panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
            guard panel.runModal() == .OK, let url = panel.url else { return }

            let text = TranscriptExportLogic.text(for: record, format: format)
            do {
                try text.write(to: url, atomically: true, encoding: String.Encoding.utf8)
                exportMessage = nil
            } catch {
                exportMessage = Localized.text("Couldn’t save the file: \(error.localizedDescription)")
            }
        }
    }

    /// Копирует дословный текст расшифровки (без таймкодов) в буфер обмена.
    func copyTranscript(of job: TranscriptionJob) async {
        switch await loadRecord(for: job) {
        case .failure(let message):
            exportMessage = message
        case .found(let record):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(record.dialogue, forType: .string)
            exportMessage = nil
        }
    }

    /// Итог поиска записи в хранилище (`loadRecord(for:)`) — не `Result<_, Error>`: сообщение
    /// об отказе здесь уже готовый пользовательский текст, оборачивать строку в `Error` только
    /// ради соответствия протоколу было бы усложнением без пользы.
    enum TranscriptLookup {
        case found(FileTranscriptRecord)
        case failure(String)
    }

    /// Читает хранилище по требованию и находит запись, соответствующую источнику задачи
    /// (`TranscriptExportLogic.record(for:in:)`). И отсутствие хранилища (раздел собран без
    /// живой зависимости — превью, `MainWindowView` до подключения хранилища), и отсутствие
    /// самой записи, и сбой чтения хранилища различаются текстом — тот же принцип, что у
    /// `TranscribeViewLogic.rejectionMessage`: человек не должен гадать, что пошло не так.
    func loadRecord(for job: TranscriptionJob) async -> TranscriptLookup {
        guard let transcriptStore else {
            return .failure(Localized.text("Transcript storage is not available."))
        }

        let found: FileTranscriptRecord?
        do {
            found = try await TranscriptExportLogic.load(job.source, store: transcriptStore, calls: calls?.store)
        } catch {
            return .failure(Localized.text("Couldn’t read saved transcripts: \(error.localizedDescription)"))
        }

        guard let record = found else {
            let name = TranscribeViewLogic.displayName(for: job.source)
            return .failure(Localized.text("No saved transcript found for “\(name)” yet."))
        }
        return .found(record)
    }
}
