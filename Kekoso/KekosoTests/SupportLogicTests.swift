//
//  SupportLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

@Suite("Раздел Support (SupportLogic)")
struct SupportLogicTests {
    // MARK: - Адрес

    @Test("адрес поддержки — один на всё приложение")
    func emailIsTheSingleSupportAddress() {
        #expect(SupportLogic.email == "hello@kekoso.app")
    }

    // MARK: - Диагностика

    @Test("диагностика собирает версию приложения, версию macOS и активную модель (R5)")
    func diagnosticsCarryVersionOSAndModel() {
        let diagnostics = SupportLogic.diagnostics(
            appVersion: "1.0 (1)",
            osVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 3, patchVersion: 1),
            activeModelIdentifier: ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier
        )

        #expect(diagnostics.appVersion == "1.0 (1)")
        #expect(diagnostics.osVersion == "macOS 15.3.1")
        #expect(diagnostics.model == ModelDescriptor.parakeetTDTv3Int8Catalogued.displayName)
    }

    @Test("без активной модели строка модели читается как «none selected» (AC7)")
    func diagnosticsSayNoneWhenNoModelSelected() {
        let diagnostics = SupportLogic.diagnostics(
            appVersion: "1.0 (1)",
            osVersion: OperatingSystemVersion(majorVersion: 14, minorVersion: 4, patchVersion: 0),
            activeModelIdentifier: nil
        )

        #expect(diagnostics.model == "none selected")
    }

    @Test("незнакомый идентификатор модели показывается как есть, а не теряется (AC7)")
    func diagnosticsKeepUnknownModelIdentifier() {
        let diagnostics = SupportLogic.diagnostics(
            appVersion: "1.0 (1)",
            osVersion: OperatingSystemVersion(majorVersion: 14, minorVersion: 4, patchVersion: 0),
            activeModelIdentifier: "some-model-we-removed-from-the-catalogue"
        )

        #expect(diagnostics.model == "some-model-we-removed-from-the-catalogue")
    }

    @Test("версия macOS без патча пишется тремя числами — «macOS 15.0.0», а не «macOS 15»")
    func osVersionAlwaysCarriesThreeNumbers() {
        let diagnostics = SupportLogic.diagnostics(
            appVersion: "0.0 (0)",
            osVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0),
            activeModelIdentifier: nil
        )

        #expect(diagnostics.osVersion == "macOS 15.0.0")
    }

    @Test("текст диагностики — три строки, по одной на факт (R5)")
    func diagnosticsTextIsThreeLabelledLines() {
        let text = SupportLogic.diagnosticsText(
            SupportLogic.Diagnostics(appVersion: "1.0 (1)", osVersion: "macOS 15.3.1", model: "Parakeet TDT v3")
        )
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        #expect(lines.count == 3)
        #expect(lines[0] == "Kekoso: 1.0 (1)")
        #expect(lines[1] == "macOS 15.3.1")
        #expect(lines[2] == "Model: Parakeet TDT v3")
    }

    // MARK: - Письмо

    @Test("тема письма называет версию — без неё письма о разных сборках неразличимы (AC3)")
    func subjectNamesTheVersion() {
        #expect(SupportLogic.subject(appVersion: "1.0 (1)") == "Kekoso 1.0 (1) — feedback")
    }

    @Test("тело письма начинается с пустого места под текст человека, диагностика — ниже (R5)")
    func bodyLeavesRoomForThePersonBeforeDiagnostics() {
        let body = SupportLogic.body(diagnosticsText: "Kekoso: 1.0 (1)\nmacOS 15.3.1\nModel: none selected")

        #expect(body.hasSuffix("Kekoso: 1.0 (1)\nmacOS 15.3.1\nModel: none selected"))
        #expect(body.contains("Model: none selected"))
        // Первая строка пустая: курсор почтового клиента встаёт перед диагностикой,
        // а не после неё — иначе человек пишет письмо под подписью.
        #expect(body.hasPrefix("\n"))
    }

    @Test("mailto собирается из темы и тела с переводами строк (AC8)")
    func mailtoURLSurvivesSpacesAndNewlines() throws {
        let url = try #require(
            SupportLogic.mailtoURL(
                subject: "Kekoso 1.0 (1) — feedback",
                body: "\n\nKekoso: 1.0 (1)\nmacOS 15.3.1\nModel: none selected"
            )
        )

        #expect(url.scheme == "mailto")
        #expect(url.absoluteString.contains(SupportLogic.email))
        #expect(url.absoluteString.contains("%0A"))
        #expect(!url.absoluteString.contains("\n"))
        #expect(!url.absoluteString.contains(" "))
    }

    @Test("плюс в теле письма кодируется — иначе почтовый клиент прочитает его как пробел")
    func mailtoURLEncodesPlus() throws {
        let url = try #require(SupportLogic.mailtoURL(subject: "a+b", body: "c+d"))

        #expect(!url.absoluteString.contains("+"))
        #expect(url.absoluteString.contains("%2B"))
    }

    @Test("получатель письма стоит в пути ссылки, а не в параметрах")
    func mailtoURLPutsRecipientInPath() throws {
        let url = try #require(SupportLogic.mailtoURL(subject: "s", body: "b"))

        #expect(url.absoluteString.hasPrefix("mailto:\(SupportLogic.email)?"))
    }

    // MARK: - Строки экрана

    @Test("подпись кнопки копирования переключается на подтверждение (AC4)")
    func copyButtonConfirmsTheCopy() {
        #expect(SupportLogic.copyButtonTitle(isCopied: false) == "Copy email")
        #expect(SupportLogic.copyButtonTitle(isCopied: true) == "Copied")
    }

    @Test("экран зовёт написать про баг и про идею — оба повода названы (R2, AC2)")
    func screenTextNamesBothBugsAndIdeas() {
        let text = SupportLogic.headline + " " + SupportLogic.explanation

        #expect(text.lowercased().contains("bug"))
        #expect(text.lowercased().contains("idea"))
        #expect(SupportLogic.sectionTitle == "Support")
        #expect(SupportLogic.writeButtonTitle == "Write to us")
    }

    @Test("текст про непошедший почтовый клиент указывает на копирование (R7, AC5)")
    func mailClientFailureTextPointsAtCopying() {
        #expect(SupportLogic.mailClientFailureText.lowercased().contains("copy"))
    }

    @Test("экран не обещает, что приложение вообще ничего не отправляет (REV-1)")
    func explanationDoesNotOverclaimSilence() {
        // В разделе «О программе» перечислены сетевые запросы, включая проверку обновлений.
        let text = SupportLogic.explanation.lowercased()

        #expect(!text.contains("sends us nothing"))
        #expect(!text.contains("sends nothing"))
        // Узкое и верное утверждение: нет отчётов о падениях и нет сбора использования.
        #expect(text.contains("no crash reports"))
        #expect(text.contains("no usage data"))
    }

    @Test("сообщение о неоткрывшемся почтовом клиенте не называет причину, которой может не быть (REV-3)")
    func mailClientFailureTextDoesNotGuessTheCause() {
        // Тот же текст показывается и когда клиента нет, и когда не собрался mailto:.
        // Названная причина в одном из двух случаев была бы неправдой.
        #expect(!SupportLogic.mailClientFailureText.lowercased().contains("no app set up"))
    }

    @Test("подпись над диагностикой честно говорит, что эти строки уедут в письме (R5)")
    func diagnosticsCaptionSaysItTravelsWithTheEmail() {
        #expect(SupportLogic.diagnosticsCaption.lowercased().contains("email"))
    }
}
