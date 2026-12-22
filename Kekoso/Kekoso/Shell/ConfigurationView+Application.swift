//
//  ConfigurationView+Application.swift
//  Kekoso
//

import SwiftUI

/// Раздел `Application` целиком: обновления, автозапуск и срок хранения истории.
///
/// Вынесен из `ConfigurationView` отдельным файлом по тому же доводу, что `+Appearance.swift`
/// и `+Shortcuts.swift`: четвёртая секция прямо в основном файле перевалила бы его за предел
/// длины, который держит swiftlint.
extension ConfigurationView {
    /// Секция настроек приложения: проверка обновлений вручную и автоматически (R6, AC7),
    /// запуск при входе в систему и срок хранения истории.
    ///
    /// Ни одно из трёх значений не хранится в разделе как «настройка»: автопроверка живёт
    /// у апдейтера, автозапуск — в системе (`SMAppService`), срок — в `AppPreferences`.
    /// `@State` здесь нужен только затем, чтобы SwiftUI пересчитал `body` после переключения,
    /// и при появлении раздела все три синхронизируются с настоящим источником — он мог
    /// измениться в обход этого экрана (System Settings, вторая копия приложения).
    var applicationSection: some View {
        Section("Application") {
            languageRow

            LabeledContent("Update application") {
                Button("Check for Updates…") {
                    updates()?.checkForUpdates()
                }
                .disabled(!ConfigurationLogic.canCheckNow(updates()))
            }

            Toggle(isOn: $automaticUpdates) {
                rowLabel(
                    "Check for updates automatically",
                    // Пояснение живёт в `ConfigurationLogic` строкой каталога, а сюда попадает
                    // ключом: тексту место рядом с решением, которое он объясняет, а перевод
                    // ищется по тому же ключу, что и у остальных подписей раздела.
                    explanation: ConfigurationLogic.automaticUpdatesExplanationKey
                )
            }
            .toggleStyle(.switch)
            .disabled(updates() == nil)
            .onChange(of: automaticUpdates) { _, isOn in
                ConfigurationLogic.applyAutomaticUpdates(isOn, to: updates())
            }

            Toggle(isOn: $launchAtLogin) {
                rowLabel(
                    "Launch on login",
                    explanation: "Kekoso waits in the menu bar from the moment you log in."
                )
            }
            .toggleStyle(.switch)
            .disabled(loginItem == nil)
            .onChange(of: launchAtLogin) { _, isOn in
                applyLaunchAtLogin(isOn)
            }

            if let loginItemFailure {
                Label(loginItemFailure, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Picker(selection: $historyRetention) {
                ForEach(HistoryRetention.allCases, id: \.self) { retention in
                    Text(retention.title).tag(retention)
                }
            } label: {
                rowLabel(
                    "Keep history for",
                    // «History», а не «recordings»: звук диктовки на диск не попадает вовсе
                    // (см. doc-комментарий `HistoryRetention`), и обещать удаление записей,
                    // которых нет, значило бы обещать несделанное.
                    explanation: "Dictations and file transcripts older than this are deleted automatically."
                )
            }
            .pickerStyle(.menu)
            .onChange(of: historyRetention) { _, newValue in
                preferences.historyRetention = newValue
                onHistoryRetentionChanged()
            }
        }
        .onAppear {
            automaticUpdates = ConfigurationLogic.automaticUpdates(of: updates())
            launchAtLogin = loginItem?.isEnabled ?? false
        }
    }

    /// Строка выбора языка интерфейса — первой в разделе.
    ///
    /// Первой, потому что она меняет весь остальной текст экрана: человек, открывший
    /// настройки на непонятном ему языке, обязан найти переключатель раньше, чем начнёт
    /// разбирать подписи остальных строк. Самоназвания языков (`Deutsch`, `日本語`) помогают
    /// ровно этому — они читаются независимо от того, на каком языке сейчас интерфейс.
    ///
    /// `Auto` названо тем же словом, что вариант «по системе» у темы двумя разделами выше:
    /// два соседних выбора с одинаковым смыслом не должны называться по-разному.
    ///
    /// Колбэка наверх нет: записи в `AppPreferences` достаточно — `appLanguage()` слушает
    /// `UserDefaults.didChangeNotification` и пересобирает окна сам, без перезапуска.
    private var languageRow: some View {
        Picker(selection: $interfaceLanguage) {
            Text("Auto").tag(AppLanguage?.none)
            Divider()
            ForEach(AppLanguage.allCases, id: \.self) { language in
                Text(verbatim: language.title).tag(AppLanguage?.some(language))
            }
        } label: {
            rowLabel(
                "Language",
                explanation: "Auto follows the language of macOS. Recognition languages are chosen per model."
            )
        }
        .pickerStyle(.menu)
        .onChange(of: interfaceLanguage) { _, newValue in
            preferences.interfaceLanguage = newValue
        }
        // Та же обратная сторона, что у темы: значение могло измениться в обход пикера —
        // другим процессом (`defaults write`) или второй копией приложения.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            interfaceLanguage = preferences.interfaceLanguage
        }
    }

    /// Название строки и пояснение под ним — одна и та же пара в четырёх строках подряд.
    ///
    /// Оба параметра — `LocalizedStringKey`, а не `String`: `Text(String)` показывает строку
    /// как есть, мимо каталога переводов, и подписи настроек остались бы английскими на любом
    /// языке интерфейса. Тип параметра здесь — единственное, что отличает переведённую строку
    /// от непереведённой, потому что вызывающие передают литерал.
    private func rowLabel(_ title: LocalizedStringKey, explanation: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(explanation)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Применяет переключатель автозапуска к системе.
    ///
    /// Система вправе отказать (сборка без подписи, приложение вне `/Applications`, запрет
    /// политики), и тогда переключатель обязан вернуться туда, где система на самом деле, —
    /// иначе экран показывал бы включённый автозапуск, которого нет. Возврат значения снова
    /// пройдёт через `.onChange`, но повторной попытки не вызовет: к этому моменту
    /// `launchAtLogin` уже равен `loginItem.isEnabled`, и запись того же значения ничего
    /// не меняет.
    private func applyLaunchAtLogin(_ isOn: Bool) {
        guard let loginItem else { return }
        do {
            try loginItem.setEnabled(isOn)
            loginItemFailure = nil
        } catch {
            loginItemFailure = LoginItemLogic.failureExplanation
            launchAtLogin = loginItem.isEnabled
        }
    }
}
