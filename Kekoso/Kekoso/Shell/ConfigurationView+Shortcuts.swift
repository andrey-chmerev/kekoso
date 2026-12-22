//
//  ConfigurationView+Shortcuts.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Порядок и подписи строк раздела `Keyboard Shortcuts` (R1, AC1, R11) — данные, а не
/// решения, поэтому лежат рядом с секцией, а не в `ShortcutRecorderLogic`: та отвечает на
/// вопрос «что за сочетание», а не «как называется строка».
nonisolated enum ShortcutSectionLogic {
    /// Одна строка раздела: слот и то, что о нём написано в интерфейсе.
    struct Row: Identifiable {
        let id: ShortcutAction
        /// Подпись и пояснение — `LocalizedStringKey`: обе приходят литералами из списка ниже
        /// и уезжают прямо в `Text`, где ключ переводится сам.
        let title: LocalizedStringKey
        let caption: LocalizedStringKey
    }

    /// Порядок показа — жест старта, жест отмены, затем два необязательных слота, — тот же,
    /// что в spec.md (R1) и в исследовании.
    static let rows: [Row] = [
        Row(id: .toggleRecording, title: "Toggle Recording", caption: "Starts and stops recording"),
        Row(id: .cancelRecording, title: "Cancel Recording", caption: "Discards the active recording"),
        Row(id: .pushToTalk, title: "Push to Talk", caption: "Hold to record, release when done"),
        Row(id: .mouse, title: "Mouse shortcut", caption: "Tap to toggle, or hold and release when done"),
        // Последней и после диктовочных: это другой сценарий — не голос в поле ввода, а запись
        // разговора целиком, — и разбивать им группу диктовки значило бы путать два режима.
        Row(
            id: .callRecording,
            title: "Call Recording",
            caption: "Records system audio and your microphone"
        )
    ]
}

/// Работает ли раздел вообще — то есть слышит ли приложение клавиатуру.
///
/// Отдельным типом от `ShortcutSectionLogic`: тот описывает строки раздела (данные), а здесь
/// решение — показывать ли предупреждение и какое, — и оно обязано проверяться тестом. Без
/// него раздел врал молча: строки с назначенными сочетаниями выглядели рабочими, а событий
/// приложение не получало вовсе, потому что `CGEventTap` не поднялся (поле 2026-09-01:
/// `hotkey monitor failed to start: accessibilityPermissionMissing` в логе — и ни следа этого
/// на экране, где человек как раз и проверяет свои сочетания).
nonisolated enum ShortcutAccessLogic {
    /// Предупреждение над строками раздела. `nil` — доступ выдан, предупреждать не о чем.
    ///
    /// Молчание при `.authorized` — не оптимизация показа, а условие доверия к разделу:
    /// постоянная плашка «а вдруг чего-то не хватает» научила бы её не читать ровно к тому
    /// моменту, когда она действительно нужна.
    static func warning(accessibility: PermissionStatus) -> String? {
        guard accessibility != .authorized else { return nil }
        return Localized.text("""
            Shortcuts stay silent until Kekoso has Accessibility access — macOS delivers \
            keystrokes only to apps that have it.
            """)
    }
}

/// Раздел `Keyboard Shortcuts` целиком: строки записи сочетаний, по одной на `ShortcutAction`.
///
/// Вынесен из `ConfigurationView` отдельным файлом по тому же доводу, что и `+Appearance.swift`:
/// добавление ещё одной секции прямо в основной файл перевалило бы его за предел длины,
/// который держит swiftlint.
extension ConfigurationView {
    /// Секция настроек (R1, R2, R3, R9, R10, R11): `ShortcutRecorderView` на каждый
    /// `ShortcutAction` из `ShortcutSectionLogic.rows`, поверх общего набора назначений `shortcuts`.
    var shortcutsSection: some View {
        Section("Keyboard Shortcuts") {
            accessibilityWarning
            ForEach(ShortcutSectionLogic.rows) { row in
                ShortcutRecorderView(
                    action: row.id,
                    title: row.title,
                    caption: row.caption,
                    allBindings: shortcutsBinding,
                    recordingSlot: $recordingSlot
                )
            }
        }
        // Значения могли поменяться в обход строк — другим процессом (`defaults write`) или
        // второй копией приложения. Тот же приём, что у темы и вида окна записи по соседству.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            shortcuts = preferences.shortcuts
        }
        // Единственное место, которое зовёт `onRecordingShortcutChanged` на переходе значения
        // (REV-1): раньше каждая строка звала его сама на своих `startRecording()`/
        // `stopRecording()`, и щелчок по другой строке мог позвать `true` новой строки раньше,
        // чем `false` прежней долетал бы до неё, — итог зависел от порядка, в котором SwiftUI
        // перерисовывает соседей. Теперь источник правды один — общий `recordingSlot`, и наверх
        // уходит только факт его перехода «есть кто-то пишущий» ↔ «никто не пишет», без риска
        // разъехаться по порядку.
        .onChange(of: recordingSlot) { _, newValue in
            onRecordingShortcutChanged(newValue != nil)
        }
        // Страховка на уровне вью (REV-15), не единственная линия обороны — вторая и более
        // важная стоит на стороне владельца, в `AppEnvironment.setShortcutRecording` (см. её
        // doc-комментарий). Уход со страницы настроек посреди записи сочетания (клик по другому
        // пункту сайдбара) уничтожает это поддерево, включая `.onChange` выше, в той же
        // транзакции, в которой `ConfigurationView.recordingSlot` — его же владелец — сбрасывается
        // строкой в `.onDisappear`: мутация состояния, чей владелец в этой же операции выбывает
        // из дерева, не гарантирует ещё один проход диффинга, так что `.onChange` мог не
        // сработать вовсе. `.onDisappear` секции — задокументированный SwiftUI-сигнал именно для
        // «вью реально покидает экран», а не для «состояние поменялось», поэтому здесь сообщение
        // об окончании уходит безусловно, если на момент исчезновения запись ещё шла. Двойной
        // вызов (если `.onChange` всё же успел) безвреден: `setShortcutRecording(false)`
        // идемпотентен.
        .onDisappear {
            if recordingSlot != nil {
                onRecordingShortcutChanged(false)
            }
        }
        // Разрешение выдают не здесь, а в System Settings, и колбэка на его смену система не
        // даёт (см. doc-комментарий `PermissionsService`). Человек уходит переключать тумблер и
        // возвращается — этот момент и есть единственный надёжный сигнал перечитать статус.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
        // Раздел открывают и закрывают чаще, чем приложение теряет и получает фокус: статус,
        // прочитанный при создании сервиса, к этому моменту мог устареть.
        .onAppear { permissions.refresh() }
    }

    /// Предупреждение о том, что сочетания не сработают вовсе. Показывается над строками, а не
    /// под ними: читать список назначений, ни одно из которых не работает, человек начинает
    /// сверху.
    @ViewBuilder
    private var accessibilityWarning: some View {
        if let warning = ShortcutAccessLogic.warning(accessibility: permissions.accessibilityStatus) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                // Кнопка ведёт в ту же панель, что и шаг онбординга: разрешение выдаётся
                // руками в System Settings, и заставлять человека искать её самому — работа,
                // которую приложение обязано сделать за него.
                // Та же подпись, что у кнопки шага разрешений в онбординге («Open Settings»),
                // а не своя формулировка: человек видит эти два экрана в одном приложении, и
                // одна и та же кнопка не должна называться по-разному.
                Button("Open Settings") {
                    permissions.openSettings(.accessibility)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
        }
    }

    /// Двусторонняя связь между строками рекордера и хранилищем (R9): запись применяется сразу
    /// в трёх местах разом — во внутреннее состояние (следующая строка того же кадра должна
    /// увидеть уже занятое сочетание и поймать конфликт), в `AppPreferences.shortcuts`, и в
    /// живой хоткей через `onHotkeyChanged` — тем же путём, каким прежняя секция `Shortcut`
    /// применяла смену режима и клавиши.
    private var shortcutsBinding: Binding<ShortcutBindings> {
        Binding(
            get: { shortcuts },
            set: { newValue in
                shortcuts = newValue
                preferences.shortcuts = newValue
                onHotkeyChanged()
            }
        )
    }
}
