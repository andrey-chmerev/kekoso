//
//  MCPView.swift
//  Kekoso
//

import KekosoMCPKit
import SwiftUI

/// Раздел MCP: переключатель «отдавать инструменты агентам», список отдаваемых инструментов
/// (`MCPToolCatalogue`, с пометкой разрушающих), карточки подключённых клиентов
/// (`MCPClientCardView`), очередь подтверждений с журналом вызовов
/// (`MCPConfirmationListView`/`MCPJournalView`) и постоянная строка о том, что уходит в сеть
/// не от самого Kekoso, а от подключённого агента.
///
/// Собирает три части, сделанные тремя параллельными задачами, в один экран — сам ничего
/// не решает про поиск клиентов или сравнение их конфигов (это `MCPClientLocator`/
/// `MCPClientConfigLogic`), только прокидывает готовые замыкания дальше, тем же приёмом,
/// каким `MainWindowView` прокидывает `modelStore`/`transcriptionQueue` в свои разделы.
struct MCPView: View {
    /// Доступен ли путь через YouTube-ссылку (AC12 каталога) — тот же флаг, что решает,
    /// предлагать ли `transcribe_url` агенту вообще.
    let youTubeAvailable: () -> Bool

    /// Сохранённое значение переключателя. Инжектируется закрытием, а не прямым
    /// `AppPreferences()` в `init`, чтобы превью и тесты не читали настоящий
    /// `UserDefaults.standard` — тот же приём, что `activeModelIdentifierProvider`
    /// в `ModelsLibraryView`.
    let mcpEnabledProvider: () -> Bool

    /// Запись нового значения переключателя. По умолчанию только пишет настройку; реальная
    /// сборка (`AppEnvironment.makeMCPView()`) поверх этого ещё поднимает или гасит сокет
    /// (`reconfigureMCPSocket()`) — раздел сам о сокете не знает.
    let setMCPEnabled: (Bool) -> Void

    /// Сохранённое значение второго тумблера — доступа агента к истории, расшифровкам и
    /// записям созвонов (`AppPreferences.mcpHistoryAccess`, `MCPHistoryTools`). Отдельной парой
    /// провайдер/сеттер, а не флагом внутри первого: это разные решения человека, и включённая
    /// отдача инструментов не должна молча означать согласие отдать всё продиктованное.
    let historyAccessProvider: () -> Bool

    /// Запись нового значения тумблера доступа к истории. Сокета не касается — в отличие от
    /// `setMCPEnabled`, канал от этой настройки не зависит: гейт стоит на исполнении четырёх
    /// инструментов чтения, а не на приёме соединений.
    let setHistoryAccess: (Bool) -> Void

    /// Абсолютный путь к вложенному хелперу `kekoso-mcp` — тот же, что уходит в конфиг
    /// клиента (см. `MCPHelperBundlingTests`). Значение, а не замыкание: путь не меняется
    /// в рамках жизни процесса.
    let helperPath: String

    /// Найденность клиента на машине (R24, `MCPClientLocator`).
    let locateClient: (MCPClientKind) -> MCPClientLocation

    /// Уже существующая запись `kekoso` в конфиге клиента, если есть (`MCPClientCommandReader`).
    let existingClientCommand: (MCPClientKind) -> String?

    /// Установка штатным средством клиента (R26, `MCPClientInstaller`). Тот же вызов чинит и
    /// устаревший путь — `MCPClientInstaller.install(_:)` не различает «не установлено» и
    /// «путь устарел», он просто (пере)записывает актуальную запись.
    let installClient: (MCPClientKind) -> MCPInstallOutcome

    /// Снятие записи `kekoso` у клиента (`MCPClientInstaller.remove(_:)`). Отдельная
    /// зависимость, а не флаг у `installClient`: у снятия свой набор исходов, и подменять
    /// его в тесте надо независимо от установки.
    let removeClient: (MCPClientKind) -> MCPRemovalOutcome

    /// Текущие заявки очереди подтверждений разрушающих инструментов (R19).
    let pendingConfirmations: () -> [MCPConfirmationQueue.PendingConfirmation]
    /// `MCPConfirmationQueue.status(of:)`.
    let confirmationStatus: (UUID) -> MCPConfirmationLogic.Status
    /// `MCPConfirmationQueue.confirm(id:)`.
    let confirmConfirmation: (UUID) throws -> Void
    /// `MCPConfirmationQueue.deny(id:)`.
    let denyConfirmation: (UUID) -> Void

    /// `MCPCallJournal.entries` на момент чтения.
    let journalEntries: () -> [MCPCallJournalEntry]

    @State private var isEnabled: Bool
    @State private var historyAccess: Bool
    @AppStorage("mcpSetupAccess") private var setupAccess = false
    @AppStorage("mcpSpeakerAccess") private var speakerAccess = false
    @State private var integrationAccess: Bool
    private let setIntegrationAccess: (Bool) -> Void
    @State private var profileAccess: Bool
    private let setProfileAccess: (Bool) -> Void
    @State private var rows: [MCPViewLogic.ToolRow]

    /// Меняется после каждой попытки установки/обновления пути клиента — применяется как
    /// `.id(_:)` к карточке, чтобы та пересчитала своё состояние в `init` заново (карточка
    /// сама, по построению, не умеет обновляться после `onInstall`/`onUpdatePath`, см. её
    /// doc-комментарий).
    @State private var clientCardsRevision = 0

    init(
        youTubeAvailable: @escaping () -> Bool = { YouTubeAvailability.isEnabled },
        mcpEnabledProvider: @escaping () -> Bool = { AppPreferences().mcpEnabled },
        setMCPEnabled: @escaping (Bool) -> Void = { newValue in
            var preferences = AppPreferences()
            preferences.mcpEnabled = newValue
        },
        historyAccessProvider: @escaping () -> Bool = { AppPreferences().mcpHistoryAccess },
        setHistoryAccess: @escaping (Bool) -> Void = { newValue in
            var preferences = AppPreferences()
            preferences.mcpHistoryAccess = newValue
        },
        integrationAccessProvider: @escaping () -> Bool = { AppPreferences().mcpIntegrationAccess },
        setIntegrationAccess: @escaping (Bool) -> Void = { value in
            var preferences = AppPreferences()
            preferences.mcpIntegrationAccess = value
        },
        profileAccessProvider: @escaping () -> Bool = { AppPreferences().mcpProfileAccess },
        setProfileAccess: @escaping (Bool) -> Void = { newValue in
            var preferences = AppPreferences()
            preferences.mcpProfileAccess = newValue
        },
        helperPath: String = MCPView.defaultHelperPath,
        locateClient: @escaping (MCPClientKind) -> MCPClientLocation = { MCPClientLocator().locate($0) },
        existingClientCommand: @escaping (MCPClientKind) -> String? = {
            MCPClientCommandReader.existingCommand(for: $0)
        },
        installClient: @escaping (MCPClientKind) -> MCPInstallOutcome = { kind in
            MCPClientInstaller(helperPath: MCPView.defaultHelperPath).install(kind)
        },
        removeClient: @escaping (MCPClientKind) -> MCPRemovalOutcome = { kind in
            MCPClientInstaller(helperPath: MCPView.defaultHelperPath).remove(kind)
        },
        pendingConfirmations: @escaping () -> [MCPConfirmationQueue.PendingConfirmation] = { [] },
        confirmationStatus: @escaping (UUID) -> MCPConfirmationLogic.Status = { _ in .unknown },
        confirmConfirmation: @escaping (UUID) throws -> Void = { _ in },
        denyConfirmation: @escaping (UUID) -> Void = { _ in },
        journalEntries: @escaping () -> [MCPCallJournalEntry] = { [] }
    ) {
        self.youTubeAvailable = youTubeAvailable
        self.mcpEnabledProvider = mcpEnabledProvider
        self.setMCPEnabled = setMCPEnabled
        self.historyAccessProvider = historyAccessProvider
        self.setHistoryAccess = setHistoryAccess
        self.helperPath = helperPath
        self.locateClient = locateClient
        self.existingClientCommand = existingClientCommand
        self.installClient = installClient
        self.removeClient = removeClient
        self.pendingConfirmations = pendingConfirmations
        self.confirmationStatus = confirmationStatus
        self.confirmConfirmation = confirmConfirmation
        self.denyConfirmation = denyConfirmation
        self.journalEntries = journalEntries
        // Состояние читается здесь, а не в `.task`: тот выполняется после первого кадра, и
        // раздел успевал бы мигнуть переключателем в положении «выключено» человеку, который
        // уже включил доступ.
        _isEnabled = State(initialValue: mcpEnabledProvider())
        _historyAccess = State(initialValue: historyAccessProvider())
        _integrationAccess = State(initialValue: integrationAccessProvider())
        self.setIntegrationAccess = setIntegrationAccess
        _profileAccess = State(initialValue: profileAccessProvider())
        self.setProfileAccess = setProfileAccess
        _rows = State(initialValue: MCPViewLogic.rows(youTubeAvailable: youTubeAvailable()))
    }

    /// Путь к вложенному хелперу внутри этого бандла — тот же `Contents/MacOS/kekoso-mcp`,
    /// который проверяет `MCPHelperBundlingTests`.
    static var defaultHelperPath: String {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("MacOS")
            .appendingPathComponent("kekoso-mcp")
            .path
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("MCP")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(KekosoTheme.textPrimary)

                accessCard(
                    $isEnabled, title: "Expose tools to agents",
                    detail: MCPViewLogic.toggleExplanationText, requiresMCP: false
                )
                .onChange(of: isEnabled) { _, value in setMCPEnabled(value) }

                accessCard(
                    $setupAccess, title: "Let agents configure Kekoso",
                    detail: Localized.text("""
                        Allow setup checks and changes to the recording window, sounds and speaker \
                        separation. Profiles require separate access.
                        """)
                )

                historyAccessCard
                accessCard(
                    $speakerAccess, title: "Let agents manage speakers",
                    detail: Localized.text(
                        "Requires history access. Agents can name speakers and save voices on this Mac."
                    )
                )
                .disabled(!historyAccess)
                accessCard(
                    $profileAccess, title: "Let agents manage dictation profiles",
                    detail: Localized.text("""
                        Agents can read prompts and change models, shortcuts and app rules. \
                        Future dictations may be sent to a cloud provider. API keys stay private.
                        """)
                )
                .onChange(of: profileAccess) { _, value in setProfileAccess(value) }

                accessCard(
                    $integrationAccess, title: "Let agents manage integrations",
                    detail: Localized.text(
                        "Agents can check connections and start sign-in. Only you enter or remove keys."
                    )
                )
                .onChange(of: integrationAccess) { _, value in setIntegrationAccess(value) }

                // MARK: - Connected clients
                connectedClientsSection

                toolsCard

                // MARK: - Confirmation queue & call journal
                MCPConfirmationListView(
                    pendingConfirmations: pendingConfirmations,
                    status: confirmationStatus,
                    confirm: confirmConfirmation,
                    deny: denyConfirmation
                )
                MCPJournalView(entries: journalEntries)

                disclosureFooter
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Второй тумблер — доступ агента к тому, что Kekoso уже записал: истории диктовки,
    /// расшифровкам файлов и записям созвонов.
    ///
    /// Отдельной карточкой сразу под первым, а не строкой в списке инструментов: человек
    /// принимает здесь второе решение, и оно дороже первого — остальные инструменты работают
    /// с тем, что он сам передал агенту в вызове, а эти четыре открывают всё, что он когда-либо
    /// продиктовал. Выключенный тумблер не прячет инструменты из списка ниже — они остаются
    /// видны и отвечают отказом (см. doc-комментарий `MCPHistoryTools`), поэтому пояснение
    /// говорит именно про доступ, а не про наличие.
    private var historyAccessCard: some View {
        accessCard($historyAccess, title: "Let agents read your history and recordings",
                   detail: MCPViewLogic.historyAccessExplanationText)
            .onChange(of: historyAccess) { _, newValue in setHistoryAccess(newValue) }
    }

    private func accessCard(
        _ access: Binding<Bool>, title: LocalizedStringKey, detail: String, requiresMCP: Bool = true
    ) -> some View {
        Toggle(isOn: access) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textPrimary)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .disabled(requiresMCP && !isEnabled)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    /// Одна карточка на каждый `MCPClientKind` (R24-R27) — три известных клиента, в порядке
    /// `MCPClientKind.allCases`: Claude Code, Claude Desktop, Codex/ChatGPT desktop.
    private var connectedClientsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connected clients")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)

            ForEach(MCPClientKind.allCases, id: \.rawValue) { kind in
                clientCard(for: kind)
            }
        }
    }

    /// `entry` не строится, если `helperPath` не абсолютный (`MCPClientConfigLogic.makeEntry`) —
    /// такое значение недостижимо на реальной машине (см. `defaultHelperPath`), но карточка
    /// не имеет смысла без действительной записи, поэтому в этом случае она просто не рисуется,
    /// а не падает.
    @ViewBuilder
    private func clientCard(for kind: MCPClientKind) -> some View {
        if let entry = MCPClientConfigLogic.makeEntry(helperPath: helperPath) {
            MCPClientCardView(
                kind: kind,
                entry: entry,
                location: { locateClient(kind) },
                existingCommand: { existingClientCommand(kind) },
                onInstall: { performClientAction(kind) },
                onUpdatePath: { performClientAction(kind) },
                onRemove: { performClientRemoval(kind) }
            )
            .id("\(kind.rawValue)-\(clientCardsRevision)")
        }
    }

    /// `MCPClientInstaller.install(_:)` покрывает и первую установку, и починку устаревшего
    /// пути одним и тем же вызовом (он не различает «не установлено» и «путь устарел», см.
    /// его doc-комментарий) — отсюда одна функция на оба действия карточки.
    private func performClientAction(_ kind: MCPClientKind) {
        _ = installClient(kind)
        clientCardsRevision += 1
    }

    /// Снятие меняет ту же ревизию, что и установка: карточка по построению не умеет
    /// пересчитывать себя сама (см. её doc-комментарий), а после снятия показать «Already
    /// installed» было бы прямой ложью о состоянии конфига.
    private func performClientRemoval(_ kind: MCPClientKind) {
        _ = removeClient(kind)
        clientCardsRevision += 1
    }

    /// Список отдаваемых инструментов (R29): имя, описание и пометка у разрушающих — тех, что
    /// каталог отметил `destructiveHint`.
    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tools")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textPrimary)
                Text("\(rows.count) tools, \(MCPViewLogic.destructiveCount(in: rows)) destructive")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textSecondary)
            }

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    Divider()
                        .overlay(KekosoTheme.stroke)
                }
                toolRow(row)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    private func toolRow(_ row: MCPViewLogic.ToolRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(row.id)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(KekosoTheme.textPrimary)
                if row.isDestructive {
                    Label("Destructive", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(KekosoTheme.warning)
                }
            }
            Text(row.description)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Постоянная строка о данных (R23) — подпись на месте, не модальное окно и не
    /// всплывающее предупреждение.
    private var disclosureFooter: some View {
        Text(MCPViewLogic.dataDisclosureText)
            .font(.system(size: 11))
            .foregroundStyle(KekosoTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

#Preview("MCP") {
    MCPView(
        youTubeAvailable: { true },
        mcpEnabledProvider: { false },
        setMCPEnabled: { _ in }
    )
    .frame(width: 640, height: 760)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("MCP — enabled") {
    MCPView(
        youTubeAvailable: { true },
        mcpEnabledProvider: { true },
        setMCPEnabled: { _ in },
        historyAccessProvider: { true },
        setHistoryAccess: { _ in }
    )
    .frame(width: 640, height: 760)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
