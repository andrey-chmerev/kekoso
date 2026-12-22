//
//  AboutView.swift
//  Kekoso
//

import SwiftUI

/// Атрибуции сторонних компонентов.
///
/// Это не вежливость, а обязательство лицензии. Код FluidAudio под Apache-2.0, но **веса
/// моделей** — под лицензиями авторов весов (CC-BY-4.0 у обеих Parakeet требует указания
/// автора и ссылки на текст лицензии, FunASR Model License у SenseVoice требует указания
/// источника). Отсутствие атрибуции делает распространение приложения нарушением, причём
/// молчаливым: ничего не сломается, просто продукт окажется вне лицензии.
///
/// `models` строится из `ModelCatalogue`, а не пишется списком руками: тогда добавление
/// шестой модели в каталог физически не может оставить её без атрибуции в About — тест
/// `everyModelInCatalogueHasAttribution` проверяет это на каждой записи каталога.
nonisolated enum Attribution {
    /// Атрибуция одной модели каталога: автор весов и лицензия названы в тексте, ссылка на
    /// текст лицензии — отдельным полем, чтобы вёрстка могла сделать её кликабельной ссылкой.
    struct ModelAttribution: Equatable, Hashable {
        let credit: String
        let licenseName: String
        let licenseURL: URL
    }

    /// Библиотека распознавания и её лицензия.
    static let engineLibrary = "FluidAudio"
    static let engineLicenseName = "Apache License 2.0"
    static let engineLicenseURL = URL(string: "https://www.apache.org/licenses/LICENSE-2.0")

    /// Строка атрибуции библиотеки.
    static var engineCredit: String {
        Localized.text("Model loading and inference use \(engineLibrary), licensed under the \(engineLicenseName).")
    }

    /// Версия из бандла. `CFBundleShortVersionString` плюс номер сборки — в отчётах об
    /// ошибках без номера сборки версии неразличимы.
    ///
    /// Живёт здесь, в `nonisolated`-типе, а не во вьюхе: её читает и раздел Support, где текст
    /// письма собирается вне главного актора.
    static func bundleVersion() -> String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    /// Атрибуция каждой модели каталога — автор весов (`vendor.name`), лицензия и ссылка на
    /// её текст берутся из `ModelDescriptor`, а не из литералов здесь.
    static let models: [ModelAttribution] = ModelCatalogue.all.map { descriptor in
        ModelAttribution(
            credit: Localized.text("""
                Speech recognition can use the \(descriptor.displayName) model by \
                \(descriptor.vendor.name), licensed under \(descriptor.license.name).
                """),
            licenseName: descriptor.license.name,
            licenseURL: descriptor.license.url
        )
    }
}

/// Честный перечень сетевых вызовов (R14) — что уходит с этого Мака, куда и зачем.
nonisolated enum NetworkDisclosure {
    static var promise: String {
        Localized.text("""
            Your voice never leaves this Mac. A cloud profile can send text for editing or translation.
            """)
    }

    /// Заголовок перечня — сразу перед списком того, что уходит в сеть.
    static var sectionTitle: String { Localized.text("What leaves this Mac") }

    /// Загрузка моделей (Task 15/17/21) — Models library (R1, R2) умеет ставить несколько
    /// моделей, и каждая качается своим установщиком (`AsrModels`, `ModelHub`, `WhisperKit`)
    /// с HuggingFace, а не с `kekoso.app` — молчать об этом на экране, обещающем честный
    /// перечень сетевых вызовов, значит врать про источник.
    static var modelDownloadText: String {
        Localized.text("""
            Model download — once per model, only when you choose to install it in Models library. \
            Downloads model weights from HuggingFace, never from kekoso.app.
            """)
    }

    /// Проверка обновлений (R4/R9) — Sparkle раз в сутки забирает `appcast.xml` с
    /// `updates.kekoso.app`. Это обычный HTTP-запрос за файлом: ни ключа, ни идентификатора
    /// устройства в нём нет, и установка не начинается, пока пользователь не согласится.
    static var updateCheckText: String {
        Localized.text("""
            Update check — once a day, to updates.kekoso.app. Downloads a list of released \
            versions and nothing about you goes with the request. If a newer version is there, \
            Kekoso asks before downloading or installing it.
            """)
    }

    /// Скачивание звука по ссылке (R1, R11) — раздел Transcribe умеет принять ссылку на
    /// YouTube, и `YouTubeKitAudioSource` идёт за дорожкой на `youtube.com`/`googlevideo.com`.
    /// Вызов не периодический и не фоновый: он случается ровно тогда, когда человек сам вставил
    /// ссылку. Молчать о нём нельзя ровно по той же причине, по какой здесь названы модели, —
    /// перечень обещан честным; а строка «что не уходит» ниже без него читалась бы как
    /// обещание, которого приложение уже не даёт.
    ///
    /// В сборке Setapp пункта нет: там вся функция ссылок выключена (`YouTubeAvailability`),
    /// и обещать сетевой вызов, которого не будет, — та же неправда, только с другой стороны.
    static var youtubeDownloadText: String {
        Localized.text("""
            Link transcription — only when you paste a link yourself. Sends the video address to \
            YouTube and downloads its audio track. Nothing about you goes with the request, and \
            the audio is transcribed on this Mac like any other file.
            """)
    }

    static var profileText: String {
        Localized.text("""
            Dictation modes can send your prompt and text to Codex CLI, Claude Code or OpenRouter \
            and its model provider. oMLX runs locally. OpenRouter profiles load the model list from \
            openrouter.ai. Verify in Integrations sends your key there. Audio is never sent.
            """)
    }

    static var whatNeverLeavesText: String {
        Localized.text("""
            Your audio, files and usage statistics never leave this Mac. Kekoso never sends your \
            serial number. Connected MCP clients can access your dictionary and, with separate \
            permission, your dictated text. Cloud profiles can process text for editing or translation.
            """)
    }

    /// Перечень целиком, в порядке отображения — чтобы вёрстка и тест ходили по одному и
    /// тому же источнику правды. Пункт про ссылки — под флагом сборки: см. его doc-комментарий.
    /// `profileText` стоит после ссылок и перед «что не уходит» — тем же порядком, что и
    /// в задаче: сначала все вызовы, которые случаются, последним — черта под ними.
    static let items: [String] = {
        var entries = [modelDownloadText, updateCheckText]
        if YouTubeAvailability.isEnabled {
            entries.append(youtubeDownloadText)
        }
        entries.append(profileText)
        entries.append(whatNeverLeavesText)
        return entries
    }()
}

/// Раздел About: версия и обязательные атрибуции.
struct AboutView: View {
    /// Версия приложения. Инжектируется, чтобы превью не зависело от бандла.
    let version: String

    /// Та же строка о судьбе данных, что стоит внизу раздела MCP (R29, R23) — источник правды
    /// один, `MCPViewLogic.dataDisclosureText`, а не второй литерал здесь: два места с одной
    /// формулировкой расходятся на первой же правке, и человек увидит в них разное про одно и
    /// то же. Здесь она читается ровно так же честно: About обещает on-device работу конвейера
    /// распознавания, а этот раздел говорит про MCP отдельно, третьей стороной.
    static let dataDisclosureText = MCPViewLogic.dataDisclosureText

    init(version: String = AboutView.bundleVersion()) {
        self.version = version
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Kekoso")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(KekosoTheme.textPrimary)
                    Text("Version \(version)")
                        .font(.system(size: 12))
                        .foregroundStyle(KekosoTheme.textTertiary)
                }

                Text("On-device dictation for macOS. \(NetworkDisclosure.promise)")
                    .font(.system(size: 13))
                    .foregroundStyle(KekosoTheme.textSecondary)

                VStack(alignment: .leading, spacing: 10) {
                    Text(NetworkDisclosure.sectionTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KekosoTheme.textPrimary)

                    ForEach(NetworkDisclosure.items, id: \.self) { item in
                        Text(item)
                            .font(.system(size: 12))
                            .foregroundStyle(KekosoTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .kekosoBlock()

                VStack(alignment: .leading, spacing: 14) {
                    Text("Credits")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KekosoTheme.textPrimary)

                    ForEach(Attribution.models, id: \.self) { attribution in
                        credit(text: attribution.credit, linkTitle: attribution.licenseName,
                               url: attribution.licenseURL)
                    }
                    credit(text: Attribution.engineCredit, linkTitle: Attribution.engineLicenseName,
                           url: Attribution.engineLicenseURL)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .kekosoBlock()

                Text(AboutView.dataDisclosureText)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func credit(text: String, linkTitle: String, url: URL?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let url {
                Link("Read the \(linkTitle)", destination: url)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.blue)
            }
        }
    }

    /// Версия из бандла — псевдоним `Attribution.bundleVersion()`.
    ///
    /// Сама функция переехала в `Attribution`, потому что версия сборки — факт о бандле, а не
    /// об экране About: её спрашивает и раздел Support, собирая тело письма, а он не имеет
    /// права зависеть от вьюхи (и не может — `AboutView` живёт на главном акторе, а сборка
    /// письма обязана оставаться `nonisolated`).
    static func bundleVersion() -> String {
        Attribution.bundleVersion()
    }
}

#Preview("About") {
    AboutView(version: "1.0 (1)")
        .frame(width: 620, height: 480)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
