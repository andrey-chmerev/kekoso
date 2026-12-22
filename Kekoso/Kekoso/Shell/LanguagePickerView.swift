//
//  LanguagePickerView.swift
//  Kekoso
//

import SwiftUI

/// Пикер языка распознавания с поиском.
///
/// Не `Picker`, а кнопка с поповером — из-за размера списка. У Whisper сто языков, и штатное
/// всплывающее меню macOS показывает их одной колонкой на весь экран, без поля поиска:
/// добраться до «Slovenian» можно только прокруткой. Поле ввода поверх отфильтрованного списка
/// — единственный вид, в котором сотня строк остаётся пригодной для выбора; отбор живёт в
/// `LanguagePickerLogic` и проверяется тестами.
///
/// Списком, а не `List`: `List` внутри поповера тянет собственный фон и отступы AppKit-таблицы
/// и в карточке модели выглядит инородно. Прокручиваемый `VStack` подчиняется теме приложения.
struct LanguagePickerView: View {
    /// Выбранный язык; `nil` — `Auto`.
    let language: ASRLanguage?

    /// Языки, доступные этой модели (`ModelDescriptor.selectableLanguages`).
    let languages: [ASRLanguage]

    /// Показывать ли строку `Auto` (REV-33) — `false` у цели перевода в `TranslationView`,
    /// где «определить автоматически» не имеет смысла (переводить-то всё равно нужно на что-то
    /// конкретное). По умолчанию `true`, чтобы существующие потребители (распознавание, очередь)
    /// не менялись.
    var includesAuto: Bool = true

    let onChange: (ASRLanguage?) -> Void

    @State private var isPresented = false
    @State private var query = ""

    var body: some View {
        Button {
            isPresented = true
        } label: {
            HStack(spacing: 4) {
                Text(LanguagePickerLogic.title(for: language))
                    .font(.system(size: 11))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textSecondary)
            }
        }
        .buttonStyle(GhostButtonStyle())
        .controlSize(.small)
        .accessibilityLabel("Recognition language")
        .accessibilityValue(LanguagePickerLogic.title(for: language))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            popoverContent
        }
    }

    private var popoverContent: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            optionList
        }
        .frame(width: 240, height: 280)
        // Поиск начинается с чистого поля: поповер закрылся — прошлый запрос больше не нужен,
        // а увиденный при следующем открытии список из трёх строк выглядел бы как поломка.
        .onDisappear { query = "" }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
            TextField("Search languages", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var optionList: some View {
        let options = LanguagePickerLogic.options(for: languages, query: query, includesAuto: includesAuto)
        if options.isEmpty {
            // Пустой список без объяснения читается как зависший поиск.
            Text("No language matches “\(query)”")
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(options) { option in
                        optionRow(option)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func optionRow(_ option: LanguagePickerLogic.Option) -> some View {
        Button {
            onChange(option.language)
            isPresented = false
        } label: {
            HStack(spacing: 6) {
                Text(option.title)
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.textPrimary)
                Spacer(minLength: 6)
                if let code = option.code {
                    Text(code.uppercased())
                        .font(.system(size: 10).monospaced())
                        .foregroundStyle(KekosoTheme.textTertiary)
                }
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(KekosoTheme.blue)
                    // Галочка держит место и у невыбранных строк: иначе имена языков
                    // разъезжались бы по ширине при каждом перемещении выбора.
                    .opacity(option.language == language ? 1 : 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#Preview("Language Picker") {
    VStack(alignment: .leading, spacing: 12) {
        LanguagePickerView(language: nil, languages: ASRLanguageCatalogue.whisper, onChange: { _ in })
        LanguagePickerView(
            language: ASRLanguage(code: "de"),
            languages: ASRLanguageCatalogue.parakeetV3,
            onChange: { _ in }
        )
    }
    .padding()
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
