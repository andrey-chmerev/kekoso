//
//  SidebarView.swift
//  Kekoso
//

import SwiftUI

/// Раздел главного окна.
///
/// Часть разделов в этой итерации — заглушки, и они присутствуют в сайдбаре намеренно:
/// пункт с честной пометкой «coming soon» сообщает, куда движется продукт, а пункт,
/// открывающий пустоту, выглядит как поломка. Признак заглушки живёт здесь, рядом с
/// разделом, а не в вёрстке — иначе при появлении настоящего экрана его легко забыть снять.
enum SidebarSection: String, CaseIterable, Identifiable {
    case home
    case startAI
    case transcribe
    case recordings
    case vocabulary
    case mcp

    /// Хранилище ключа OpenRouter для профилей (`IntegrationsView`, R14) — рядом с MCP
    /// намеренно: оба раздела про внешние контуры, которым приложение доверяет данные.
    case integrations

    case modes
    case configuration
    case modelsLibrary
    case history

    /// Поддержка: куда писать про баг и про идею (`SupportView`). Стоит последней строкой
    /// намеренно — это раздел, в который приходят из-за поломки, а не в ходе работы, и место
    /// у края списка помогает ему не мешать ежедневным разделам, оставаясь на виду.
    case support

    var id: String { rawValue }

    /// Название раздела на языке интерфейса.
    ///
    /// `MCP` не переводится и переводу не подлежит: это имя протокола, одинаковое во всех
    /// языках, — как «HTTP» или «USB».
    var title: String {
        switch self {
        case .startAI:
            return Localized.text("Start with AI")
        case .home:
            return Localized.text("Home")
        case .transcribe:
            return Localized.text("Transcribe")
        case .recordings:
            return Localized.text("Recordings")
        case .vocabulary:
            return Localized.text("Vocabulary")
        case .mcp:
            return "MCP"
        case .integrations:
            return Localized.text("Integrations")
        case .modes:
            return Localized.text("Dictation modes")
        case .configuration:
            return Localized.text("Configuration")
        case .modelsLibrary:
            return Localized.text("Models library")
        case .history:
            return Localized.text("History")
        case .support:
            return Localized.text("Support")
        }
    }

    var systemImage: String {
        switch self {
        case .startAI:
            return "sparkles"
        case .home:
            return "house"
        case .transcribe:
            return "waveform"
        case .recordings:
            return "phone.badge.waveform"
        case .vocabulary:
            return "character.book.closed"
        case .mcp:
            return "puzzlepiece.extension"
        case .integrations:
            return "link"
        case .modes:
            return "wand.and.stars"
        case .configuration:
            return "gearshape"
        case .modelsLibrary:
            return "cube.box"
        case .history:
            return "clock.arrow.circlepath"
        case .support:
            // Спасательный круг, а не знак вопроса: знак вопроса обещает справку, которой
            // в разделе нет, — там только связь с автором.
            return "lifepreserver"
        }
    }

    /// Работает ли раздел в этой итерации.
    var isPlaceholder: Bool {
        switch self {
        case .home, .startAI, .transcribe, .recordings, .vocabulary, .mcp,
             .integrations, .modes,
             .configuration, .modelsLibrary, .history, .support:
            return false
        }
    }

    /// Разделы, которые в этой итерации что-то делают.
    static var working: [SidebarSection] {
        allCases.filter { !$0.isPlaceholder }
    }

}

struct SidebarView: View {
    @Binding var selection: SidebarSection
    var onAbout: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            List(SidebarSection.allCases, selection: $selection) { section in
                NavigationLink(value: section) {
                    Label {
                        HStack(spacing: 6) {
                            Text(section.title)
                            if section.isPlaceholder {
                                Text("soon")
                                    .foregroundStyle(KekosoTheme.textSecondary)
                                    .kekosoBadge()
                            }
                        }
                    } icon: {
                        Image(systemName: section.systemImage)
                    }
                }
            }
            .listStyle(.sidebar)
            // Фирменный акцент выделения строки, а не `.listItemTint(_:)`: последний на macOS
            // переопределяет системный акцент, который пользователь выбрал сам в General
            // settings, а HIG прямо пишет, что в сайдбаре ожидают увидеть именно его.
            // `.tint(_:)` красит `NavigationLink`-подсветку, не трогая при этом материал
            // строки и её метрики — те по-прежнему берутся у системы.
            .tint(KekosoTheme.violet)

            Divider()
            authorFooter
        }
    }

    private var authorFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(decorative: "AuthorPortrait")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 1))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Created by")
                        .font(.caption)
                        .foregroundStyle(KekosoTheme.textSecondary)
                    Text("Andrey Chmerev")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .help("Independent AI researcher")
            HStack(spacing: 0) {
                ForEach(AuthorProfile.allCases, id: \.self) { profile in
                    Link(destination: profile.url) {
                        Text(verbatim: profile.rawValue)
                            .font(.callout.weight(.medium))
                            .frame(minWidth: 26, minHeight: 26)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(profile.url.absoluteString)
                    .accessibilityLabel(Text("Andrey Chmerev") + Text(verbatim: " · " + profile.rawValue))
                }
                Spacer(minLength: 0)
                Button(action: onAbout) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 15))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("About")
                .accessibilityLabel("About")
            }
            .foregroundStyle(KekosoTheme.textSecondary)
            .padding(.horizontal, -4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

nonisolated enum AuthorProfile: String, CaseIterable {
    case github = "GitHub"
    case youtube = "YouTube"
    case xProfile = "X"

    var url: URL {
        let address: String
        switch self {
        case .github: address = "https://github.com/andrey-chmerev"
        case .youtube: address = "https://www.youtube.com/@andrey.chmerev"
        case .xProfile: address = "https://x.com/a_chmerev"
        }
        guard let url = URL(string: address) else { preconditionFailure("Некорректная ссылка на профиль") }
        return url
    }
}

#Preview("Боковая панель") {
    SidebarView(selection: .constant(.home))
        .frame(width: 220, height: 600)
}
