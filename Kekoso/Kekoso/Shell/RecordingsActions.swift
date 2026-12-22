//
//  RecordingsActions.swift
//  Kekoso
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Действия над готовой записью: копирование, выгрузка, показ в Finder, повторное распознавание
/// и удаление.
///
/// Отдельным расширением раздела — тем же приёмом, что `TranscribeExportActions` для очереди:
/// вёрстка списка и работа с буфером обмена, панелями сохранения и файловой системой — разные
/// занятия, и держать их в одном файле значило бы мешать чтение обоих.
extension RecordingsView {
    /// Меню действий записи.
    func actionsMenu(for recording: CallRecording) -> some View {
        GlassIconMenuButton(
            systemImage: "square.and.arrow.up",
            entries: TranscriptExportLogic.Format.allCases.map { format in
                .item(title: format.menuTitle) { export(recording, format: format) }
            } + [
                .separator,
                .item(title: Localized.text("Copy Text"), systemImage: "document.on.document") {
                    copyText(of: recording)
                },
                .item(title: Localized.text("Show in Finder"), systemImage: "folder") {
                    revealInFinder(recording)
                },
                .separator,
                .item(title: Localized.text("Transcribe Again"), systemImage: "arrow.clockwise") {
                    coordinator.retranscribe(id: recording.id)
                }
            ]
        )
        .accessibilityLabel("Actions for the recording from \(RecordingsViewLogic.title(for: recording))")
        .help("Save the transcript, copy it, show the audio in Finder, or transcribe again")
    }

    /// Удаление — отдельной кнопкой рядом с меню, как в очереди Transcribe.
    ///
    /// Пунктом меню удаление было спрятано за два действия там, где остальные списки приложения
    /// (`TranscribeQueueList`, `VocabularyEntryRow`) убирают строку одним нажатием. Одинаковые
    /// действия должны выглядеть одинаково, иначе человек ищет в меню то, что рядом лежит на виду.
    ///
    /// `trash` и краснеющий под курсором значок — те же, что у соседей, и по той же причине:
    /// крестик на macOS значит «закрыть», а здесь строка не закрывается. Но последствие тут
    /// тяжелее, чем в очереди: там удаляется только строка, а расшифровка остаётся в History,
    /// здесь же уходит и запись разговора, и звук. Поэтому подсказка говорит об этом прямо.
    func deleteButton(for recording: CallRecording) -> some View {
        GlassIconActionButton(systemImage: "trash", hoverTint: KekosoTheme.danger) {
            coordinator.delete(id: recording.id)
        }
        .accessibilityLabel("Delete the recording from \(RecordingsViewLogic.title(for: recording))")
        .help("Delete this recording — the transcript and both audio tracks are removed from this Mac")
    }

    /// Кладёт стенограмму в буфер обмена вместе с метками сторон.
    func copyText(of recording: CallRecording) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(RecordingExportLogic.plainText(for: recording), forType: .string)
    }

    /// Пишет стенограмму в выбранный человеком файл.
    ///
    /// Отказ записи показывается сообщением, а не глотается `try?`: молчаливо не сохранившийся
    /// файл человек обнаружит через неделю, когда стенограмма понадобится.
    func export(_ recording: CallRecording, format: TranscriptExportLogic.Format) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = RecordingExportLogic.defaultFileName(for: recording, format: format)
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let text = RecordingExportLogic.text(for: recording, format: format)
            try text.write(to: url, atomically: true, encoding: String.Encoding.utf8)
            coordinator.notice = nil
        } catch {
            coordinator.notice = Localized.text("Couldn’t save the file: \(error.localizedDescription)")
        }
    }

    /// Показывает папку записи в Finder — оттуда человек забирает сам звук.
    func revealInFinder(_ recording: CallRecording) {
        guard let folder = coordinator.folderURL(for: recording.id) else {
            coordinator.notice = Localized.text("The audio for this recording is no longer on disk.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}
