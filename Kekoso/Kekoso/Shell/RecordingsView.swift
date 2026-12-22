//
//  RecordingsView.swift
//  Kekoso
//

import SwiftUI

/// Раздел «Recordings»: записи созвонов и их стенограммы.
///
/// Читает состояние у координатора, а не хранит своё: единственный, кто знает, идёт ли запись и
/// что с ней происходит, — `CallRecordingCoordinator`. Второе мнение об этом на экране однажды
/// разошлось бы с правдой ровно в тот момент, когда человек на него смотрит.
struct RecordingsView: View {
    @ObservedObject var coordinator: CallRecordingCoordinator

    @State private var expandedRecordingID: UUID?
    @State private var editing: SpeakerSelection?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let notice = coordinator.notice {
                    noticeBanner(notice)
                }

                if let detection = coordinator.speakerDetection {
                    SpeakerDetectionView(detection: detection)
                }

                if let library = coordinator.voiceLibrary { SavedVoicesView(library: library) }

                headphonesTip

                if coordinator.recordings.isEmpty {
                    emptyState
                } else {
                    ForEach(coordinator.recordings) { recording in
                        RecordingRow(
                            recording: recording,
                            isExpanded: expandedRecordingID == recording.id,
                            onToggleExpanded: { toggleExpanded(recording.id) },
                            onSpeaker: { number, name, example in
                                editing = SpeakerSelection(recording: recording.id, number: number,
                                                           name: name, example: example)
                            },
                            actions: {
                                // Действия появляются только у записи, с которой уже можно
                                // работать: у идущей копировать нечего, а удаление увело бы
                                // файл из-под пишущего в него захвата.
                                if RecordingsViewLogic.isActionable(recording) {
                                    if coordinator.speakerWork == recording.id {
                                        ProgressView().controlSize(.small)
                                    } else if recording.state == .ready, !recording.lines.isEmpty,
                                              !recording.lines.contains(where: { $0.speaker != nil }) {
                                        GlassIconActionButton(systemImage: "person.2") {
                                            Task {
                                                do {
                                                    try await coordinator.separateSpeakers(recording.id)
                                                    expandedRecordingID = recording.id
                                                } catch {
                                                    coordinator.notice = error.localizedDescription
                                                }
                                            }
                                        }
                                        .help("Separate speakers")
                                        .accessibilityLabel("Separate speakers")
                                    }
                                    actionsMenu(for: recording)
                                    deleteButton(for: recording)
                                }
                            }
                        )
                    }
                }
            }
            .padding(20)
        }
        .sheet(item: $editing) { selection in
            SpeakerEditor(selection: selection) { name, remember in
                try await coordinator.assignSpeaker(selection.number, in: selection.recording,
                                                     name: name, remember: remember)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    coordinator.toggle()
                } label: {
                    if coordinator.isRecording {
                        Label("Stop Call Recording", systemImage: "stop.fill")
                    } else {
                        Label("Start Call Recording", systemImage: "record.circle")
                    }
                }
                .labelStyle(.titleAndIcon)
                .accessibilityIdentifier("recordings.toggleRecording")
            }
        }
    }

    private func toggleExpanded(_ id: UUID) {
        expandedRecordingID = expandedRecordingID == id ? nil : id
    }

    /// Совет про наушники. Показывается всегда, а не только при пустом разделе: человек читает
    /// его перед следующим созвоном, а не перед первым — к первому он этот экран ещё не открывал.
    ///
    /// Намеренно не баннер-предупреждение: ничего не сломалось, и жёлтый треугольник рядом с
    /// нормально работающей записью читался бы как ошибка.
    private var headphonesTip: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "headphones")
                .foregroundStyle(KekosoTheme.textTertiary)
            Text(RecordingsViewLogic.headphonesTip)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(RecordingsViewLogic.emptyStateTitle)
                .font(.system(size: 13, weight: .semibold))
            Text(RecordingsViewLogic.emptyStateMessage)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(KekosoTheme.warning)
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)

            // Кнопка появляется только у подсказки про разрешение: у остальных сообщений
            // (кончилось место, устройство ушло) в Системных настройках делать нечего, и
            // кнопка вела бы человека не туда.
            if text == CallRecordingNotices.systemAudioSilent {
                Button("Open Settings") {
                    CallRecordingNotices.openPrivacySettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
            }

            Button {
                coordinator.notice = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(KekosoTheme.textTertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }
}

/// Те же действия в строке меню, чтобы записью можно было управлять с клавиатуры и без
/// открытого раздела. Наблюдаем сам координатор: старт через хоткей тоже обновляет команды.
struct RecordingsCommands: Commands {
    @ObservedObject var coordinator: CallRecordingCoordinator

    var body: some Commands {
        CommandMenu("Recordings") {
            Button("Start Call Recording") { coordinator.start() }
                .disabled(coordinator.isRecording)
            Button("Stop Call Recording") { coordinator.stop() }
                .disabled(!coordinator.isRecording)
        }
    }
}

/// Одна запись: шапка со временем, длительностью и состоянием, под ней — лента реплик.
struct RecordingRow<Actions: View>: View {
    let recording: CallRecording
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    let onSpeaker: (Int, String, String) -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let progress = RecordingsViewLogic.progress(for: recording.state) {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
            }

            if isExpanded, !recording.lines.isEmpty {
                transcript
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()

    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(action: onToggleExpanded) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(RecordingsViewLogic.title(for: recording))
                        .font(.system(size: 13, weight: .semibold))
                    Text(RecordingsViewLogic.statusText(for: recording.state))
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(RecordingsViewLogic.durationText(recording.duration))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(KekosoTheme.textTertiary)

            actions()
        }
    }

    private var transcript: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(recording.lines.indices, id: \.self) { index in
                let line = recording.lines[index]
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Group {
                        if let number = line.speaker, line.track == .system {
                            Button {
                                onSpeaker(number, line.speakerName ?? "", line.text)
                            } label: {
                                Text(line.speakerLabel).lineLimit(2)
                                Image(systemName: "pencil").font(.caption2)
                            }
                            .buttonStyle(.plain)
                            .help("Name speaker")
                        } else {
                            Text(line.speakerLabel)
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(line.track == .microphone ? KekosoTheme.violet : KekosoTheme.blue)
                    .frame(width: 105, alignment: .leading)
                    Text(line.text)
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
