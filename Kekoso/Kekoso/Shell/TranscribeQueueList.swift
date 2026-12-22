//
//  TranscribeQueueList.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Список очереди раздела `Transcribe` (R9): строка на задачу — тип источника, имя, состояние,
/// прогресс, причина отказа, выбор языка и действия над строкой (отмена, выгрузка, удаление).
///
/// Вынесен из `TranscribeView.swift` в отдельный файл-расширение по той же причине, по которой
/// туда же уехала выгрузка расшифровки (`TranscribeExportActions.swift`, см. её doc-комментарий):
/// иначе длина файла и тела структуры выходят за базовый долг swiftlint.
///
/// Сама карточка строки остаётся на `kekosoBlock()`, а не на стекле: Liquid Glass по HIG —
/// материал функционального слоя (контролы, навигация), а строка списка — контент. Стекло в
/// строке получают только действия — кнопки, то есть ровно тот слой, которому оно положено.
extension TranscribeView {
    var queueList: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            // Шапка появляется только вместе с кнопкой: заголовок «Queue» над очевидным
            // списком задач ничего не объясняет, а вот кнопке нужно место, где стоять.
            if observer.finishedCount > 0 {
                HStack {
                    Spacer()
                    Button("Clear finished") { observer.removeFinished() }
                        .glassButton()
                        .help("Remove all finished, failed, and cancelled rows from the list")
                }
            }
            ForEach(observer.jobs.reversed()) { job in
                queueRow(job)
            }
        }
    }

    func queueRow(_ job: TranscriptionJob) -> some View {
        HStack(spacing: 12) {
            sourceIcon(for: job)

            VStack(alignment: .leading, spacing: 5) {
                Text(TranscribeViewLogic.displayName(for: job))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textPrimary)
                    .lineLimit(1)
                    // Режется середина, а не хвост: расширение и номер дубля («…-2.mp4»)
                    // стоят в конце имени, и обрезка с конца прятала бы именно их.
                    .truncationMode(.middle)

                statusLine(for: job)

                if let fraction = TranscribeViewLogic.progressFraction(for: job.state) {
                    // Тот же индикатор, что в Models library: определённый прогресс, всегда
                    // движется — обе фазы (R9) делят одну шкалу `progressFraction`, полоса не
                    // замирает и не скачет назад на границе фаз (AC13).
                    GradientProgressBar(value: fraction)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Transcribing \(TranscribeViewLogic.displayName(for: job))")
                        .accessibilityValue("\(Int(fraction * 100)) percent")
                        .accessibilityAddTraits(.updatesFrequently)
                }

                if let reason = TranscribeViewLogic.failureReason(for: job.state) {
                    Text(reason)
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            rowActions(for: job)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    /// Значок типа источника слева от имени — звук, видео или ссылка. На подложке `controlFill`,
    /// а не на стекле: это часть контента строки, а не кнопка, и стеклянный кружок рядом со
    /// стеклянными кнопками читался бы как ещё одно действие.
    private func sourceIcon(for job: TranscriptionJob) -> some View {
        Image(systemName: TranscribeViewLogic.sourceSymbol(for: job.source))
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(KekosoTheme.textSecondary)
            .frame(width: 30, height: 30)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(KekosoTheme.controlFill.opacity(0.5))
            }
            // Тип источника уже назван словами в имени файла и в статусе — значок для глаза,
            // а не для чтения вслух: скрыт от VoiceOver, чтобы не дублировать строку.
            .accessibilityHidden(true)
    }

    /// Строка состояния под именем: значок исхода плюс его название словом. Символ никогда не
    /// заменяет текст — смысл не должен держаться на одном значке и его цвете.
    private func statusLine(for job: TranscriptionJob) -> some View {
        HStack(spacing: 5) {
            if let symbol = TranscribeViewLogic.stateSymbol(for: job.state) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(statusColor(for: job.state))
            }
            Text(TranscribeViewLogic.statusText(for: job.state, source: job.source))
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
        }
    }

    /// Кладёт ссылку в буфер обмена — тем же путём, что и копирование расшифровки
    /// (`TranscribeExportActions.copyTranscript`): `NSPasteboard` требует явной очистки перед
    /// записью, иначе к новому содержимому примешивается старое другого типа.
    private func copyLink(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
    }

    /// Цвет значка исхода — только у значка, не у текста: подкрашенный текст статуса на карточке
    /// начинает спорить с именем файла за внимание.
    private func statusColor(for state: JobState) -> Color {
        switch state {
        case .done: return KekosoTheme.success
        case .failed: return KekosoTheme.danger
        case .cancelled, .waiting, .preparing, .running: return KekosoTheme.textTertiary
        }
    }

    /// Действия строки. Порядок один и тот же на всех состояниях: сначала выбор языка, потом
    /// работа с самой задачей (отмена или выгрузка), последним — удаление строки.
    @ViewBuilder
    private func rowActions(for job: TranscriptionJob) -> some View {
        HStack(spacing: 6) {
            // Пикер языка — только у ждущей строки и только если активной модели вообще есть
            // что предложить: у одноязычной Parakeet и у SenseVoice, чей движок подсказку не
            // принимает, выбирать нечего (`ModelDescriptor.selectableLanguages`).
            if TranscribeViewLogic.isLanguageEditable(job.state), !queueLanguages.isEmpty {
                LanguagePickerView(language: job.language, languages: queueLanguages) {
                    observer.setLanguage($0, for: job.id)
                }
            }

            if TranscribeViewLogic.isCancellable(job.state) {
                Button("Cancel") { observer.cancel(job.id) }
                    .glassButton()
            }

            // Ссылка ушла из подписи строки, как только приехало название, — значит должна
            // остаться под рукой: кружок копирует исходный адрес видео в буфер. У файла кнопки
            // нет вовсе (`copyableLink`), там копировать нечего.
            if let link = TranscribeViewLogic.copyableLink(for: job.source) {
                GlassIconActionButton(systemImage: "link") {
                    copyLink(link)
                }
                .accessibilityLabel("Copy video link")
                .help("Copy the video link: \(link.absoluteString)")
            }

            if TranscribeViewLogic.isExportable(job.state) {
                GlassIconActionButton(systemImage: "doc.text.magnifyingglass") {
                    Task {
                        switch await loadRecord(for: job) {
                        case .found(let record):
                            exportMessage = nil
                            previewRecord = record
                        case .failure(let message):
                            exportMessage = message
                        }
                    }
                }
                .accessibilityLabel("View transcript")
                .help("View transcript")
                exportMenu(for: job)
            }

            // Крестик стоит последним в строке и появляется вместо «Cancel», а не рядом с ним
            // (`isRemovable` — зеркало `isCancellable`): пока работа идёт, её останавливают, и
            // только законченную строку убирают с глаз. Расшифровка при этом остаётся в
            // History — удаление строки не трогает хранилище (`TranscriptionQueueLogic.removing`).
            if TranscribeViewLogic.isRemovable(job.state) {
                // `trash`, а не `xmark`: крестик на macOS значит «закрыть», а строка не
                // закрывается — она удаляется из списка. Под курсором значок краснеет,
                // предупреждая об этом до нажатия, а не после.
                GlassIconActionButton(systemImage: "trash", hoverTint: KekosoTheme.danger) {
                    observer.remove(job.id)
                }
                .accessibilityLabel("Remove \(TranscribeViewLogic.displayName(for: job)) from the list")
                .help("Remove this row from the list. The transcript stays in History.")
            }
        }
    }
}
