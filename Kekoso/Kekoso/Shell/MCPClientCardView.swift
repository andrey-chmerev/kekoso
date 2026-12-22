//
//  MCPClientCardView.swift
//  Kekoso
//

import AppKit
import KekosoMCPKit
import SwiftUI

/// Чистые решения карточки одного ИИ-клиента: как найденность клиента на машине
/// (`MCPClientLocation`) и сравнение уже существующей записи (`MCPClientConfigLogic.
/// InstallationStatus`) складываются в одно состояние карточки — и что каждое состояние
/// показывает и разрешает.
///
/// Две развилки, а не одна, потому что они отвечают на разные вопросы. Найденность —
/// «стоит ли этот клиент на машине вообще» (`MCPClientLocator`, R27: перебор путей и bundle
/// id, не `PATH`). Сравнение записи — «что уже лежит в его конфиге под именем `kekoso`»
/// (`MCPClientConfigLogic`, R26/AC19/AC20) и не имеет смысла, если самого клиента на машине
/// нет: тогда карточка обязана честно сказать «не найден» (AC16), а не гадать про запись,
/// которую физически некому было создать. Найденность поэтому не пятый исход
/// `InstallationStatus` — она стоит **над** его четырьмя исходами, а не рядом с ними.
nonisolated enum MCPClientCardLogic {
    /// Итоговое состояние карточки.
    enum State: Equatable {
        /// Найденность и запись клиента ещё не прочитаны — чтение ушло из `init` в `.task`
        /// (REV-10: разбор `~/.claude.json`/`~/.codex/config.toml` небюджетно по размеру,
        /// гонять его при каждой перестройке экрана нельзя). Промежуточное состояние карточки
        /// между появлением на экране и первым результатом `.task` — не пустой экран.
        case checking
        /// Клиента нет на машине (`MCPClientLocation.notFound`) — установка недоступна,
        /// но сниппет по-прежнему можно скопировать (AC16, R26).
        case notFound
        /// Клиент найден, записи `kekoso` в его конфиге нет.
        case notInstalled
        /// Клиент найден, наша запись, путь совпадает — ничего не переписывается (AC19).
        case upToDate
        /// Клиент найден, наша запись, но путь устарел — переезд приложения, не чужая запись.
        case stalePath(previousCommand: String)
        /// Клиент найден, но имя `kekoso` занято чужой записью — не переписывать молча (AC20).
        case foreignEntry(existingCommand: String)
    }

    /// Складывает найденность клиента и сравнение записи в одно состояние карточки.
    static func state(
        location: MCPClientLocation,
        installationStatus: MCPClientConfigLogic.InstallationStatus
    ) -> State {
        guard case .found = location else { return .notFound }
        switch installationStatus {
        case .notInstalled:
            return .notInstalled
        case .upToDate:
            return .upToDate
        case .stalePath(let previousCommand):
            return .stalePath(previousCommand: previousCommand)
        case .foreignEntry(let existingCommand):
            return .foreignEntry(existingCommand: existingCommand)
        }
    }

    /// Единая точка входа для `MCPClientCardView` — то же вычисление, что раньше было
    /// бы записано как два отдельных вызова (`compareInstallation` → `state`), собранное
    /// в одну синхронную функцию. Синхронная сама по себе (без `await`), она не решает, откуда
    /// её вызывают: раньше — из `init`, теперь — из `.task` (REV-10, см. doc-комментарий
    /// `MCPClientCardView.init`), потому что дорогое чтение диска ушло из построения значения
    /// структуры. До первого результата `.task` карточка показывает `.checking`, а не пустоту.
    static func initialState(
        location: MCPClientLocation,
        existingCommand: String?,
        ourEntry: MCPClientConfigLogic.MCPClientEntry
    ) -> State {
        let installationStatus = MCPClientConfigLogic.compareInstallation(
            existingCommand: existingCommand,
            ourEntry: ourEntry
        )
        return state(location: location, installationStatus: installationStatus)
    }
}

// MARK: - Тексты и доступность действия

extension MCPClientCardLogic {
    /// Статус, который видит человек рядом с именем клиента.
    static func statusText(for state: State) -> String {
        switch state {
        case .checking:
            return Localized.text("Checking…")
        case .notFound:
            return Localized.text("Not found")
        case .notInstalled:
            return Localized.text("Not installed")
        case .upToDate:
            return Localized.text("Already installed")
        case .stalePath:
            return Localized.text("Path is outdated")
        case .foreignEntry:
            return Localized.text("Name already in use")
        }
    }

    /// Цветовая роль статуса — решение логики, а не вьюхи (см. `KekosoTheme.SemanticTone`).
    static func statusTone(for state: State) -> KekosoTheme.SemanticTone {
        switch state {
        case .checking:
            return .tertiary
        case .notFound:
            return .tertiary
        case .notInstalled:
            return .secondary
        case .upToDate:
            return .success
        case .stalePath:
            return .warning
        case .foreignEntry:
            return .danger
        }
    }

    /// Подпись главной кнопки действия. `nil`, когда действия показывать нечего — «уже
    /// установлено» (AC19) и «занято чужим» (AC20, там решение — выбор ниже, не кнопка).
    static func primaryActionTitle(for state: State) -> String? {
        switch state {
        case .checking:
            return nil
        case .notFound, .notInstalled:
            return Localized.text("Install")
        case .upToDate, .foreignEntry:
            return nil
        case .stalePath:
            return Localized.text("Update path")
        }
    }

    /// Подпись кнопки снятия. `nil`, когда снимать нечего или не наше.
    ///
    /// Показывается ровно в двух состояниях — `upToDate` и `stalePath`: в обоих запись в
    /// конфиге наша, и убрать её мы вправе. `foreignEntry` сюда не входит намеренно и по той
    /// же причине, по какой там нет кнопки install: под именем `kekoso` стоит чужой сервер,
    /// и снять его значило бы сломать чужую настройку молча (AC20). `notInstalled`/`notFound`
    /// — снимать нечего, а кнопка, которая ничего не делает, врёт о состоянии.
    static func removalActionTitle(for state: State) -> String? {
        switch state {
        case .upToDate, .stalePath:
            return Localized.text("Remove")
        case .checking, .notFound, .notInstalled, .foreignEntry:
            return nil
        }
    }

    /// Доступна ли главная кнопка действия. `checking` ещё не знает ответа (REV-10), `notFound`
    /// не даёт установить (AC16: клиента, который нечем запустить, ставить некуда), `upToDate` —
    /// уже всё сделано (AC19), `foreignEntry` — решение только через выбор ниже, а не через
    /// тихую перезапись (AC20).
    static func isPrimaryActionEnabled(for state: State) -> Bool {
        switch state {
        case .checking, .notFound, .upToDate, .foreignEntry:
            return false
        case .notInstalled, .stalePath:
            return true
        }
    }

    /// Раскрывающийся конфиг и «Скопировать» работают всегда, независимо от состояния —
    /// это и есть R26/AC16: сниппет нужен даже тогда, когда клиента вообще нет на машине.
    static func isCopyConfigEnabled(for state: State) -> Bool {
        true
    }

    /// Пояснение конфликта имени — что именно занимает `kekoso` и почему кнопку install
    /// заменили честным текстом вместо кнопки (AC20). Переименования не существует (имя
    /// `kekoso` зашито константой в `MCPClientConfigLogic.entryName`), поэтому текст не
    /// предлагает действие, которого карточка не умеет выполнить, — решение остаётся за
    /// человеком и делается вручную, в файле конфига клиента.
    static func foreignEntryExplanation(existingCommand: String) -> String {
        Localized.text("""
            An entry named \"\(MCPClientConfigLogic.entryName)\" is already registered here for \
            another server (\(existingCommand)). Kekoso won't overwrite it — you'll need to \
            resolve this manually in the client's config file.
            """)
    }
}

/// Карточка одного ИИ-клиента: имя, найден ли, состояние записи, кнопка действия и
/// раскрывающийся точный конфиг с кнопкой «Скопировать».
///
/// Самодостаточна и превьюшится отдельно (см. `#Preview` ниже на все состояния) — вставка
/// в раздел MCP (`MCPView`) отдельной задачей, здесь карточка не знает про соседей и не
/// решает сама, кому какую версию хелпера ставить: это дело вызывающей стороны.
struct MCPClientCardView: View {
    let kind: MCPClientKind
    let entry: MCPClientConfigLogic.MCPClientEntry

    /// Найденность клиента на машине и уже существующая запись читаются закрытиями, а не
    /// прямым `MCPClientLocator()`/файловым чтением внутри `init`: вызывающая сторона решает,
    /// откуда брать эти значения (реальный поиск в `MCPView`, подставные значения в превью
    /// и в тесте).
    let location: () -> MCPClientLocation
    let existingCommand: () -> String?

    let onInstall: () -> Void
    let onUpdatePath: () -> Void
    let onRemove: () -> Void
    let onCancelConflict: () -> Void

    @State private var state: MCPClientCardLogic.State
    @State private var isExpanded = false

    init(
        kind: MCPClientKind,
        entry: MCPClientConfigLogic.MCPClientEntry,
        location: @escaping () -> MCPClientLocation,
        existingCommand: @escaping () -> String? = { nil },
        onInstall: @escaping () -> Void = {},
        onUpdatePath: @escaping () -> Void = {},
        onRemove: @escaping () -> Void = {},
        onCancelConflict: @escaping () -> Void = {}
    ) {
        self.kind = kind
        self.entry = entry
        self.location = location
        self.existingCommand = existingCommand
        self.onInstall = onInstall
        self.onUpdatePath = onUpdatePath
        self.onRemove = onRemove
        self.onCancelConflict = onCancelConflict
        // REV-10: `location()`/`existingCommand()` НЕ вызываются здесь, в отличие от
        // `MCPView.init`/`LicencePageView.init`. Там правило «читать в init, не в `.task`»
        // держится на том, что чтение дёшево (`UserDefaults`, Keychain). Здесь за закрытиями
        // стоит разбор `~/.claude.json` целиком как JSON (размер не ограничен — у активного
        // пользователя Claude Code это реально десятки КБ) и `~/.codex/config.toml` как TOML,
        // плюс запрос к `NSWorkspace`. `init` вызывается на каждую перестройку значения этой
        // структуры — а `MCPView.body` пересобирает три карточки при каждом переключении
        // тумблера «Expose tools to agents». Синхронный разбор конфига на главном акторе
        // ради простого клика по тумблеру — заметная и ничем не оправданная задержка.
        // Дешёвое значение по умолчанию — `.checking`: карточка показывает осмысленный статус
        // «Checking…», а не пустой экран, пока `.task` не подставит настоящее.
        _state = State(initialValue: .checking)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            actionArea
            configDisclosure
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
        // Настоящее состояние читается один раз за жизнь этой идентичности карточки: `.task`
        // не перезапускается при обычной перерисовке `MCPView.body` (переключение тумблера
        // не трогает identity), только когда `MCPView` явно меняет `.id(_:)` карточки после
        // install/updatePath (`clientCardsRevision`) — тот самый явный триггер, который уже
        // был в разделе.
        .task {
            state = MCPClientCardLogic.initialState(
                location: location(),
                existingCommand: existingCommand(),
                ourEntry: entry
            )
        }
    }

    private var header: some View {
        HStack {
            Text(kind.displayName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
            Spacer()
            Text(MCPClientCardLogic.statusText(for: state))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(KekosoTheme.color(for: MCPClientCardLogic.statusTone(for: state)))
        }
    }

    @ViewBuilder
    private var actionArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch state {
            case .foreignEntry(let existingCommand):
                foreignEntryChoice(existingCommand: existingCommand)
            default:
                // Обе кнопки в одной строке: у `stalePath` их сразу две — починить путь или
                // снять запись совсем, — и это две равноправные развязки одной ситуации,
                // а не главное действие с второстепенным под ним.
                HStack(spacing: 8) {
                    primaryActionButton
                    removalButton
                }
            }
            manualRemovalNote
        }
    }

    /// Снятие — не разрушающее действие в смысле данных (запись в чужом конфиге, которую мы
    /// сами и создали), поэтому обычная кнопка без подтверждения: цена ошибки — один клик
    /// «Install» обратно, и лишний диалог тут дороже самой ошибки.
    @ViewBuilder
    private var removalButton: some View {
        if let title = MCPClientCardLogic.removalActionTitle(for: state) {
            Button(title, action: onRemove)
                .glassButton()
        }
    }

    /// Клиент, у которого снятие живёт не у нас (сегодня это только Claude Desktop): вместо
    /// кнопки, которой не может быть, — где именно человеку это сделать.
    @ViewBuilder
    private var manualRemovalNote: some View {
        if let note = kind.manualRemovalNote {
            Text(note)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Конфликт имени (AC20): не кнопка install, а честное объяснение конфликта — карточка
    /// не умеет переименовывать запись (имя `kekoso` — константа `MCPClientConfigLogic.
    /// entryName`), поэтому не предлагает действие, которого не выполняет. Единственная
    /// кнопка — отмена; молчаливая перезапись чужой записи структурно невозможна.
    private func foreignEntryChoice(existingCommand: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(MCPClientCardLogic.foreignEntryExplanation(existingCommand: existingCommand))
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Cancel", action: onCancelConflict)
                .glassButton()
        }
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        if let title = MCPClientCardLogic.primaryActionTitle(for: state) {
            Button(title, action: primaryAction)
                .glassButton(emphasis: .prominent)
                .disabled(!MCPClientCardLogic.isPrimaryActionEnabled(for: state))
        }
    }

    /// `stalePath` чинит путь, а не ставит запись заново; все прочие состояния, показывающие
    /// эту кнопку (`notFound`, `notInstalled`), идут через обычную установку.
    private var primaryAction: () -> Void {
        if case .stalePath = state {
            return onUpdatePath
        }
        return onInstall
    }

    /// Точный конфиг раскрывается по требованию (R26) — команда, JSON или TOML без усечения
    /// (SEP-1024), плюс «Скопировать», доступная в любом состоянии карточки (AC16).
    private var configDisclosure: some View {
        DisclosureGroup("Show config", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal) {
                    Text(MCPClientConfigLogic.snippetText(for: kind, entry: entry))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(KekosoTheme.textSecondary)
                        .textSelection(.enabled)
                }
                Button("Copy config", action: copyConfig)
                    .glassButton()
                    .disabled(!MCPClientCardLogic.isCopyConfigEnabled(for: state))
            }
            .padding(.top, 6)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(KekosoTheme.textSecondary)
    }

    /// Копирует точный сниппет клиента в буфер — тот же приём, что
    /// `TranscribeExportActions.copyTranscript`.
    private func copyConfig() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(MCPClientConfigLogic.snippetText(for: kind, entry: entry), forType: .string)
    }
}

// MARK: - Превью

private let previewHelperPath = "/Applications/Kekoso.app/Contents/Helpers/kekoso-mcp"

@ViewBuilder
private func previewCard(
    kind: MCPClientKind,
    location: @escaping () -> MCPClientLocation,
    existingCommand: @escaping () -> String? = { nil }
) -> some View {
    if let entry = MCPClientConfigLogic.makeEntry(helperPath: previewHelperPath) {
        MCPClientCardView(kind: kind, entry: entry, location: location, existingCommand: existingCommand)
            .frame(width: 420)
            .background(KekosoTheme.windowBackground)
            .preferredColorScheme(.dark)
    }
}

#Preview("Клиент не найден") {
    previewCard(kind: .claudeCode, location: { .notFound })
}

#Preview("Не установлено") {
    previewCard(
        kind: .codex,
        location: { .found(path: "/Applications/ChatGPT.app/Contents/Resources/codex") }
    )
}

#Preview("Уже установлено") {
    previewCard(
        kind: .claudeCode,
        location: { .found(path: "/opt/homebrew/bin/claude") },
        existingCommand: { previewHelperPath }
    )
}

#Preview("Путь устарел") {
    previewCard(
        kind: .claudeDesktop,
        location: { .found(path: "/Applications/Claude.app") },
        existingCommand: { "/Applications/Setapp/Kekoso.app/Contents/Helpers/kekoso-mcp" }
    )
}

#Preview("Имя занято чужой записью") {
    previewCard(
        kind: .claudeCode,
        location: { .found(path: "/opt/homebrew/bin/claude") },
        existingCommand: { "/usr/local/bin/some-other-mcp-server" }
    )
}
