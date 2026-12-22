//
//  AboutViewTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты обязательной атрибуции.
///
/// Это не проверка вёрстки, а страховка от юридической ошибки: веса модели под CC-BY-4.0
/// требуют указания автора и ссылки на лицензию, и если текст однажды вычистят при
/// рефакторинге, ничего не сломается — приложение просто окажется вне лицензии. Тест — то
/// единственное, что при этом упадёт.
@Suite("Атрибуция (Attribution)")
struct AboutViewTests {
    /// Атрибуция модели по умолчанию (Parakeet TDT 0.6B v3 / NVIDIA / CC BY 4.0) — та запись,
    /// которую проверяли прежние тесты на единственной модели.
    private func defaultModelAttribution() throws -> Attribution.ModelAttribution {
        try #require(
            Attribution.models.first { $0.credit.contains(ModelCatalogue.defaultModel.displayName) }
        )
    }

    @Test("атрибуция строится из каталога — у каждой модели каталога есть автор, лицензия и ссылка")
    func everyModelInCatalogueHasAttribution() throws {
        #expect(Attribution.models.count == ModelCatalogue.all.count)

        for descriptor in ModelCatalogue.all {
            let entry = try #require(
                Attribution.models.first { $0.credit.contains(descriptor.displayName) },
                "нет атрибуции для \(descriptor.displayName)"
            )

            #expect(entry.credit.contains(descriptor.vendor.name))
            #expect(entry.credit.contains(descriptor.license.name))
            #expect(entry.licenseName == descriptor.license.name)
            #expect(entry.licenseURL == descriptor.license.url)
        }
    }

    @Test("обе модели Parakeet под CC BY 4.0 называют автора весов — NVIDIA")
    func bothParakeetModelsCreditNVIDIAUnderCCBY() throws {
        let parakeetModels = ModelCatalogue.all.filter { $0.license.name == "CC BY 4.0" }
        #expect(parakeetModels.count == 2)

        for descriptor in parakeetModels {
            let entry = try #require(Attribution.models.first { $0.credit.contains(descriptor.displayName) })
            #expect(entry.credit.contains("NVIDIA"))
        }
    }

    @Test("SenseVoice под FunASR Model License называет источник весов")
    func senseVoiceCreditsSourceUnderFunASRLicense() throws {
        let descriptor = try #require(ModelCatalogue.all.first { $0.license.name == "FunASR Model License" })
        let entry = try #require(Attribution.models.first { $0.credit.contains(descriptor.displayName) })

        #expect(entry.credit.contains(descriptor.vendor.name))
        #expect(entry.credit.contains("FunASR Model License"))
    }

    @Test("атрибуция называет автора весов модели по умолчанию")
    func attributionNamesTheAuthor() throws {
        let entry = try defaultModelAttribution()
        #expect(entry.credit.contains("NVIDIA"))
    }

    @Test("атрибуция называет модель по умолчанию")
    func attributionNamesTheModel() throws {
        let entry = try defaultModelAttribution()
        #expect(entry.credit.contains("Parakeet"))
    }

    @Test("атрибуция называет лицензию весов модели по умолчанию")
    func attributionNamesTheLicence() throws {
        let entry = try defaultModelAttribution()
        #expect(entry.credit.contains("CC BY 4.0"))
    }

    @Test("ссылка на текст CC BY 4.0 присутствует и ведёт на creativecommons.org")
    func licenceLinkIsPresent() throws {
        let entry = try defaultModelAttribution()

        #expect(entry.licenseURL.host()?.contains("creativecommons.org") == true)
        #expect(entry.licenseURL.scheme == "https")
    }

    @Test("лицензия FluidAudio тоже упомянута — Apache-2.0 требует уведомления")
    func engineLicenceIsCredited() throws {
        #expect(Attribution.engineCredit.contains("FluidAudio"))
        #expect(Attribution.engineCredit.contains("Apache License 2.0"))

        let url = try #require(Attribution.engineLicenseURL)
        #expect(url.host()?.contains("apache.org") == true)
    }

    @Test("версия приложения содержит и номер версии, и номер сборки")
    func versionIncludesBuildNumber() {
        let version = AboutView.bundleVersion()

        #expect(version.contains("("), "без номера сборки версии в отчётах об ошибках неразличимы")
        #expect(version.contains(")"))
    }

    // MARK: - Перечень сетевых вызовов (R14)

    @Test("обещание приватности говорит про голос и текст, а не «ничего не покидает Mac»")
    func promiseCoversVoiceAndText() {
        #expect(NetworkDisclosure.promise.contains("voice"))
        #expect(NetworkDisclosure.promise.contains("text"))
        #expect(NetworkDisclosure.promise.contains("never leave"))
    }

    @Test("обещание тишины сузилось честно: «never leave» стоит рядом с оговоркой про перевод")
    func promiseDoesNotClaimSilenceWithoutTranslationCaveat() {
        let text = NetworkDisclosure.promise

        #expect(text.contains("never leave"))
        #expect(text.contains("translation"), "иначе это обещание тишины, которое опровергает раздел про перевод")
    }

    @Test("перечень называет перевод: свой ключ в Integrations, адресата openrouter.ai, звук не уходит")
    func listNamesTranslation() {
        let text = NetworkDisclosure.profileText

        #expect(text.contains("Dictation modes"))
        #expect(text.contains("Codex CLI"))
        #expect(text.contains("oMLX"))
        #expect(text.contains("OpenRouter"))
        #expect(text.contains("openrouter.ai"))
        #expect(text.contains("Audio is never sent"))
        // REV-59 (AC17): два служебных вызова — список моделей и «Verify» — названы, иначе
        // «только когда диктуете» противоречило бы `GET /models` при открытии раздела.
        #expect(text.contains("model list"))
        #expect(text.contains("Verify"))
    }

    @Test("перечень называет загрузку моделей: источник HuggingFace, разово, по выбору пользователя")
    func listNamesModelDownload() {
        let text = NetworkDisclosure.modelDownloadText

        #expect(text.contains("Model download"))
        #expect(text.contains("once per model"))
        #expect(text.contains("HuggingFace"))
        #expect(text.contains("never from kekoso.app"), "загрузка моделей — не с kekoso.app")
    }

    @Test("перечень называет проверку обновлений существующим вызовом, а не планом")
    func listNamesUpdateCheckAsRealTraffic() {
        let text = NetworkDisclosure.updateCheckText

        #expect(text.contains("updates.kekoso.app"))
        #expect(text.contains("once a day"))
        #expect(!text.lowercased().contains("not built yet"), "проверка обновлений уже в коде")
    }

    @Test("перечень честен про то, что уходит при проверке обновлений и что установка требует подтверждения")
    func updateCheckTextIsHonestAboutPayloadAndConsent() {
        let text = NetworkDisclosure.updateCheckText

        #expect(text.lowercased().contains("nothing about you"))
        #expect(text.lowercased().contains("asks"))
    }

    @Test("серийный номер прямо назван среди того, что никогда не уходит")
    func serialNumberIsNamedAmongWhatNeverLeaves() {
        let text = NetworkDisclosure.whatNeverLeavesText

        #expect(text.contains("audio"))
        #expect(text.contains("dictated text"))
        #expect(text.contains("dictionary"))
        #expect(text.contains("usage statistics"))
        #expect(text.contains("serial number"))
    }

    @Test("«что не уходит» оговаривает перевод — иначе строка спорит с пунктом про перевод в том же перечне")
    func whatNeverLeavesTextCaveatsTranslation() {
        let text = NetworkDisclosure.whatNeverLeavesText

        #expect(text.contains("never leave"))
        #expect(text.contains("translat"), "перевод отправляет текст — «dictated text» без оговорки было бы неправдой")
    }

    @Test("перечень называет каждый сетевой вызов сборки и заканчивается тем, что не уходит")
    func itemsListCoversEveryNetworkCall() {
        // Счёт зависит от сборки: в Setapp функции ссылок нет, и пункта про неё быть не должно.
        // Проверяется поэтому не число, а состав — иначе тест фиксировал бы как эталон ровно ту
        // неполноту, ради которой он и написан (пункт про ссылки в перечне отсутствовал).
        #expect(!NetworkDisclosure.items.contains { $0.localizedCaseInsensitiveContains("licence") })
        #expect(NetworkDisclosure.items.contains(NetworkDisclosure.modelDownloadText))
        #expect(NetworkDisclosure.items.contains(NetworkDisclosure.updateCheckText))
        #expect(NetworkDisclosure.items.contains(NetworkDisclosure.profileText))
        let mentionsLinks = NetworkDisclosure.items.contains(NetworkDisclosure.youtubeDownloadText)
        #expect(mentionsLinks == YouTubeAvailability.isEnabled)

        // «Что не уходит» — всегда последним: строка подводит черту под перечнем, а не стоит
        // где-то в его середине.
        #expect(NetworkDisclosure.items.last == NetworkDisclosure.whatNeverLeavesText)
    }

    // MARK: - Строка о данных (R29)

    @Test("строка о данных на About — та же, что в разделе MCP, а не второй литерал")
    func dataDisclosureTextReusesMCPViewLogic() {
        #expect(AboutView.dataDisclosureText == MCPViewLogic.dataDisclosureText)
    }
}
