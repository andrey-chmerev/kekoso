//
//  SupportView.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Правила раздела Support.
///
/// Всё, что уходит в письме, собирается здесь — чистой функцией от уже прочитанных значений.
/// Это не педантизм: письмо нельзя проверить глазами (почтовый клиент открывается вне
/// приложения), и единственный способ убедиться, что тема, тело и `mailto:` не развалились, —
/// проверить их тестом без живого `NSWorkspace`.
nonisolated enum SupportLogic {
    /// Единственный адрес поддержки на всё приложение.
    static let email = "hello@kekoso.app"

    /// Диагностика письма — ровно то, что мы всё равно спросили бы первым ответом.
    ///
    /// Три факта, не больше: версия сборки (по ней воспроизводится поведение), версия macOS
    /// (половина проблем со звуком и вставкой — системные) и активная модель (вторая
    /// половина — модельные). Всё остальное — про машину человека, а не про наш баг.
    struct Diagnostics: Equatable {
        let appVersion: String
        let osVersion: String
        let model: String
    }

    /// Собирает диагностику из уже прочитанных значений — сама никуда не ходит.
    ///
    /// Незнакомый идентификатор модели показывается как есть, а не заменяется на «unknown»:
    /// модель могли убрать из каталога между версиями, и сырой идентификатор в письме
    /// расскажет нам больше, чем честное молчание.
    static func diagnostics(
        appVersion: String,
        osVersion: OperatingSystemVersion,
        activeModelIdentifier: String?
    ) -> Diagnostics {
        Diagnostics(
            appVersion: appVersion,
            osVersion: "macOS \(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)",
            model: modelName(for: activeModelIdentifier)
        )
    }

    /// Человеческое имя активной модели. `nil` — модель не выбрана, и это само по себе
    /// диагноз: диктовка у такого человека не работает вовсе.
    private static func modelName(for identifier: String?) -> String {
        guard let identifier else { return Localized.text("none selected") }
        return ModelCatalogue.all.first { $0.identifier == identifier }?.displayName ?? identifier
    }

    /// Текст диагностики — он же уходит в тело письма и он же показан на экране до отправки.
    ///
    /// Один источник на оба места принципиально: показать одно, а отправить другое — худший
    /// вид сюрприза в разделе, который весь про доверие.
    static func diagnosticsText(_ diagnostics: Diagnostics) -> String {
        [
            "Kekoso: \(diagnostics.appVersion)",
            diagnostics.osVersion,
            "Model: \(diagnostics.model)"
        ].joined(separator: "\n")
    }

    /// Тема письма с версией: без неё письма о разных сборках в ящике неразличимы.
    static func subject(appVersion: String) -> String {
        "Kekoso \(appVersion) — feedback"
    }

    /// Тело письма: пустое место сверху, диагностика снизу.
    ///
    /// Порядок именно такой, потому что курсор почтового клиента встаёт в начало тела. Поставь
    /// диагностику первой — человек начнёт писать под нашей подписью или сотрёт её вместе со
    /// своим первым абзацем.
    static func body(diagnosticsText: String) -> String {
        "\n\n\(diagnosticsText)"
    }

    /// `mailto:` с темой и телом.
    ///
    /// Через `URLComponents`, а не конкатенацией: тело содержит пробелы и переводы строк, и
    /// `URL(string:)` на сыром тексте вернул бы `nil` — кнопка молча перестала бы работать.
    /// `+` кодируется руками: `URLComponents` его пропускает, а часть почтовых клиентов
    /// читает `+` в query как пробел (наследие `application/x-www-form-urlencoded`).
    static func mailtoURL(subject: String, body: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = email
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body)
        ]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// Подпись кнопки копирования: подтверждение живёт на самой кнопке, а не всплывашкой —
    /// человек смотрит на кнопку, которую нажал, и ответ обязан быть там же.
    static func copyButtonTitle(isCopied: Bool) -> String {
        isCopied ? copiedButtonTitle : copyButtonTitle
    }

    // MARK: - Строки экрана

    static var sectionTitle: String { Localized.text("Support") }
    static var headline: String { Localized.text("Found a bug or have an idea?") }
    static var explanation: String {
        Localized.text("""
            Write to us. Every email is read by the person who builds Kekoso. Kekoso sends no \
            crash reports and no usage data, so a bug you don't report is a bug we don't know \
            about — and an idea you don't send is one we never hear.
            """)
    }
    static var diagnosticsCaption: String {
        Localized.text("This goes with your email, so we don't have to ask:")
    }
    static var writeButtonTitle: String { Localized.text("Write to us") }
    static var copyButtonTitle: String { Localized.text("Copy email") }
    static var copiedButtonTitle: String { Localized.text("Copied") }
    /// Сообщение говорит про исход, а не про причину: почтовый клиент не открылся и потому,
    /// что его на Маке нет, и потому, что `mailto:` не собрался. Разные причины, один и тот же
    /// выход для человека — скопировать адрес; называть в тексте одну из них значит с равной
    /// вероятностью соврать про другую.
    static var mailClientFailureText: String {
        Localized.text("""
            Kekoso couldn't open your email app. \
            Copy the address and write to us from wherever you read your mail.
            """)
    }
}

/// Раздел Support: куда писать про баг и про идею.
///
/// Три значения инжектируются замыканиями с разумными значениями по умолчанию — тем же
/// приёмом, что `ModelsLibraryView.activeModelIdentifierProvider`. Так экран собирается и
/// превьюшится без бандла с версией и без `UserDefaults`, а `MainWindowView` подставляет его
/// одной строкой, не получая ни одного нового параметра: окно и так держит три десятка
/// зависимостей, и статичный экран не повод добавлять к ним четвёртый десяток.
struct SupportView: View {
    var version: () -> String = { Attribution.bundleVersion() }
    var osVersion: () -> OperatingSystemVersion = { ProcessInfo.processInfo.operatingSystemVersion }
    var activeModelIdentifier: () -> String? = { AppPreferences().activeModelIdentifier }

    /// Подтверждение копирования живёт на самой кнопке. Задача-таймер хранится, чтобы второе
    /// нажатие отменяло первое: иначе два таймера гасят подпись по расписанию первого, и
    /// «Copied» пропадает раньше, чем человек успел его прочитать.
    @State private var isCopied = false
    @State private var copyResetTask: Task<Void, Never>?

    /// Почтовый клиент не открылся. Молчание в этом месте читается как сломанная кнопка,
    /// поэтому провал показывается текстом и уводит к копированию адреса.
    @State private var didFailToOpenMailClient = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(SupportLogic.sectionTitle)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(KekosoTheme.textPrimary)

                invitation
                contactCard
                diagnosticsCard
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear {
            // Флаг гасится вместе с таймером, а не только таймер: отменённая задача уже не
            // вернёт подпись обратно, и кнопка, пережившая уход с экрана, осталась бы
            // «Copied» навсегда — до следующего копирования.
            copyResetTask?.cancel()
            isCopied = false
        }
    }

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SupportLogic.headline)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
            Text(SupportLogic.explanation)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Адрес и обе кнопки. Адрес выделяется мышью и без кнопок: у человека может быть открыт
    /// почтовый клиент на телефоне, и тогда ему нужен не `mailto:`, а сам текст.
    private var contactCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(SupportLogic.email)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(KekosoTheme.textPrimary)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                Button(SupportLogic.writeButtonTitle, action: writeToUs)
                    .glassButton(emphasis: .prominent)
                Button(SupportLogic.copyButtonTitle(isCopied: isCopied), action: copyEmail)
                    .glassButton()
            }

            if didFailToOpenMailClient {
                Text(SupportLogic.mailClientFailureText)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    /// То же самое, что уедет в теле письма, — показано до отправки. Приложение, которое
    /// обещает «ничего не покидает ваш Mac», не имеет права молча класть в письмо сведения
    /// о машине.
    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SupportLogic.diagnosticsCaption)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
            Text(diagnosticsText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(KekosoTheme.textSecondary)
                .textSelection(.enabled)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    private var diagnosticsText: String {
        SupportLogic.diagnosticsText(
            SupportLogic.diagnostics(
                appVersion: version(),
                osVersion: osVersion(),
                activeModelIdentifier: activeModelIdentifier()
            )
        )
    }

    /// Открывает почтовый клиент. `Button` с `NSWorkspace`, а не `Link`: тот не сообщает,
    /// открылось ли что-нибудь, и на Маке без почтового клиента нажатие просто ничего бы
    /// не сделало.
    private func writeToUs() {
        guard let url = SupportLogic.mailtoURL(
            subject: SupportLogic.subject(appVersion: version()),
            body: SupportLogic.body(diagnosticsText: diagnosticsText)
        ) else {
            didFailToOpenMailClient = true
            return
        }

        didFailToOpenMailClient = !NSWorkspace.shared.open(url)
    }

    /// Кладёт в буфер ровно адрес — ни темы, ни диагностики: кнопка называется «Copy email»,
    /// и класть в буфер больше обещанного значит удивлять человека в разделе про доверие.
    /// `clearContents()` перед записью обязателен, иначе прежнее содержимое остаётся
    /// доступным другим типом.
    private func copyEmail() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(SupportLogic.email, forType: .string)

        isCopied = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            isCopied = false
        }
    }
}

#Preview("Support") {
    SupportView(
        version: { "1.0 (1)" },
        osVersion: { OperatingSystemVersion(majorVersion: 15, minorVersion: 3, patchVersion: 1) },
        activeModelIdentifier: { ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier }
    )
    .frame(width: 620, height: 420)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Support — модель не выбрана") {
    SupportView(
        version: { "1.0 (1)" },
        osVersion: { OperatingSystemVersion(majorVersion: 14, minorVersion: 4, patchVersion: 0) },
        activeModelIdentifier: { nil }
    )
    .frame(width: 620, height: 420)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
