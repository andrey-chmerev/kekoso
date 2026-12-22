//
//  ModelsLibraryViewModelTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты раздела Models library: построение строк списка, состояние без установленных
/// моделей и предупреждение перед удалением.
@Suite("Библиотека моделей (ModelsLibraryLogic)")
struct ModelsLibraryViewModelTests {
    /// Конвейер при запуске без моделей не поднимается, а первая загруженная модель становится
    /// активной без кнопки «Make active» — значит, поднять его обязана сама загрузка; в непустой
    /// библиотеке новая модель активной не становится, и работающий конвейер не трогается.
    @Test("после загрузки конвейер поднимается только если библиотека была пуста")
    func pipelineStartsOnlyAfterTheFirstInstall() {
        #expect(ModelsLibraryLogic.startsPipeline(afterInstallInto: true))
        #expect(!ModelsLibraryLogic.startsPipeline(afterInstallInto: false))
    }

    private var parakeet: ModelDescriptor { .parakeetTDTv3Int8 }

    private var otherModel: ModelDescriptor {
        ModelDescriptor(
            identifier: "some-other-model",
            displayName: "Some Other Model",
            directoryName: "some-other-model",
            repoRemotePath: "example/some-other-model",
            componentPaths: [],
            approximateTotalSizeBytes: 100_000_000
        )
    }

    // MARK: - Строки списка

    @Test("установленная модель помечена установленной")
    func installedModelIsMarked() {
        let rows = ModelsLibraryLogic.rows(installed: [parakeet], active: parakeet)

        #expect(rows.first?.isInstalled == true)
    }

    @Test("удалённая модель остаётся в списке — иначе её нельзя вернуть")
    func removedModelStaysInTheList() {
        let rows = ModelsLibraryLogic.rows(installed: [], active: nil)

        #expect(rows.count == ModelCatalogue.all.count)
        #expect(rows.first?.isInstalled == false)
    }

    @Test("активная модель помечена в списке")
    func activeModelIsMarked() {
        let rows = ModelsLibraryLogic.rows(installed: [parakeet], active: parakeet)

        #expect(rows.first?.isActive == true)
    }

    @Test("каталог расширяем — вторая модель показывается без переписывания раздела")
    func catalogueIsExtensible() {
        let rows = ModelsLibraryLogic.rows(installed: [parakeet], active: parakeet, catalogue: [parakeet, otherModel])

        #expect(rows.count == 2)
        #expect(rows[0].isInstalled)
        #expect(!rows[1].isInstalled)
        #expect(!rows[1].isActive, "активной остаётся ровно одна модель")
    }

    @Test("установленное определяется по идентификатору, а не по совпадению объектов")
    func installationIsMatchedByIdentifier() {
        let rows = ModelsLibraryLogic.rows(installed: [otherModel], active: nil, catalogue: [parakeet, otherModel])

        #expect(!rows[0].isInstalled)
        #expect(rows[1].isInstalled)
    }

    // MARK: - Активная модель из сохранённого идентификатора (AC4)

    @Test("активная модель резолвится из сохранённого идентификатора — переживает перезапуск")
    func activeModelResolvesFromStoredIdentifier() {
        let rows = ModelsLibraryLogic.rows(
            installed: [parakeet, otherModel],
            activeModelIdentifier: otherModel.identifier,
            catalogue: [parakeet, otherModel]
        )

        #expect(!rows[0].isActive)
        #expect(rows[1].isActive)
    }

    @Test("неизвестный сохранённый идентификатор не ломает резолв — падает на первую установленную")
    func unknownStoredIdentifierFallsBackToFirstInstalled() {
        let rows = ModelsLibraryLogic.rows(
            installed: [parakeet],
            activeModelIdentifier: "removed-long-ago",
            catalogue: [parakeet, otherModel]
        )

        #expect(rows[0].isActive)
        #expect(!rows[1].isActive)
    }

    // MARK: - Число языков (R3)

    @Test("число языков — подпись во множественном числе")
    func languageCountIsPluralized() {
        #expect(ModelsLibraryLogic.languageText(.parakeetTDTv3Int8Catalogued) == "25 languages")
    }

    @Test("число языков — единственное число для одного языка без заметки вендора")
    func languageCountIsSingularWithoutVendorNote() {
        let descriptor = ModelDescriptor(
            identifier: "single-language",
            displayName: "Single Language Model",
            directoryName: "single-language",
            repoRemotePath: "example/single-language",
            componentPaths: [],
            approximateTotalSizeBytes: 1,
            languageCount: 1
        )

        #expect(ModelsLibraryLogic.languageText(descriptor) == "1 language")
    }

    @Test("заметка вендора о языках заменяет число, а не дополняет его")
    func languageNoteReplacesCount() {
        #expect(ModelsLibraryLogic.languageText(.parakeetTdtCtc110m) == "English only")
        #expect(ModelsLibraryLogic.languageText(.senseVoiceSmallInt8)
            == "Chinese, Cantonese, English, Japanese, Korean")
    }

    // MARK: - Действия строки

    @Test("не установленной модели доступно ровно одно действие — Download")
    func notInstalledModelOffersOnlyDownload() {
        let row = ModelRow(descriptor: parakeet, isInstalled: false, isActive: false)

        #expect(ModelsLibraryLogic.actions(for: row) == [.download])
    }

    @Test("установленной не активной модели доступны Make active и Remove")
    func installedNotActiveModelOffersMakeActiveAndRemove() {
        let row = ModelRow(descriptor: parakeet, isInstalled: true, isActive: false)

        #expect(ModelsLibraryLogic.actions(for: row) == [.makeActive, .remove])
    }

    @Test("активной модели доступен только Remove")
    func activeModelOffersOnlyRemove() {
        let row = ModelRow(descriptor: parakeet, isInstalled: true, isActive: true)

        #expect(ModelsLibraryLogic.actions(for: row) == [.remove])
    }

    // MARK: - Доступность Make active во время записи

    @Test("Make active доступно вне записи")
    func makeActiveIsAvailableOutsideRecording() {
        #expect(ModelsLibraryLogic.makeActiveAvailability(isRecording: false) == .available)
    }

    @Test("Make active недоступно во время записи и объясняет почему (AC5)")
    func makeActiveIsUnavailableDuringRecording() {
        guard case .unavailable(let reason) = ModelsLibraryLogic.makeActiveAvailability(isRecording: true) else {
            Issue.record("ожидался .unavailable")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test("Make active недоступно, пока поднимается другая модель, и объясняет почему")
    func makeActiveIsUnavailableWhileAnotherModelIsPreparing() {
        let availability = ModelsLibraryLogic.makeActiveAvailability(
            isRecording: false,
            isPreparingAnotherModel: true
        )

        guard case .unavailable(let reason) = availability else {
            Issue.record("ожидался .unavailable")
            return
        }
        #expect(!reason.isEmpty)
        #expect(reason != ModelsLibraryLogic.makeActiveAvailability(isRecording: true).unavailabilityReason,
                "две разные причины отказа не должны звучать одинаково")
    }

    @Test("запись перевешивает подготовку: причина называет ту помеху, что важнее")
    func recordingReasonWinsOverPreparation() {
        let availability = ModelsLibraryLogic.makeActiveAvailability(
            isRecording: true,
            isPreparingAnotherModel: true
        )

        #expect(availability.unavailabilityReason
            == ModelsLibraryLogic.makeActiveAvailability(isRecording: true).unavailabilityReason)
    }

    // MARK: - Ожидание при переключении

    /// Регресс продуктового свойства, а не кода: первая подготовка модели занимает минуты
    /// (Whisper large-v3-turbo — 2 мин 35 с, SenseVoiceSmall — около десяти минут на M4 Max),
    /// и до этой правки раздел показывал в обоих случаях одну строку «Loading the model…».
    /// Трёхминутное молчание читалось как зависшее приложение — так этот случай и попал в
    /// работу под видом краша.
    @Test("первая подготовка модели названа первой, обычная — нет")
    func firstPreparationIsNamedInTheTitle() {
        let first = ModelsLibraryLogic.switchingTitle(isFirstPreparation: true)
        let later = ModelsLibraryLogic.switchingTitle(isFirstPreparation: false)

        #expect(first != later)
        #expect(first.lowercased().contains("first"))
    }

    @Test("объяснение про минуты ожидания показывается только в первый раз")
    func explanationAppearsOnlyForTheFirstPreparation() {
        let explanation = ModelsLibraryLogic.switchingExplanation(isFirstPreparation: true)

        #expect(ModelsLibraryLogic.switchingExplanation(isFirstPreparation: false) == nil)
        #expect(explanation?.contains("minutes") == true, "человек должен узнать порядок ожидания")
        #expect(explanation?.contains("once") == true, "и то, что платить за это придётся один раз")
    }

    @Test("часы ожидания идут в формате минуты:секунды")
    func elapsedTextCountsMinutesAndSeconds() {
        #expect(ModelsLibraryLogic.elapsedText(0) == "0:00 elapsed")
        #expect(ModelsLibraryLogic.elapsedText(7) == "0:07 elapsed")
        #expect(ModelsLibraryLogic.elapsedText(60) == "1:00 elapsed")
        #expect(ModelsLibraryLogic.elapsedText(155) == "2:35 elapsed")
        #expect(ModelsLibraryLogic.elapsedText(604) == "10:04 elapsed")
    }

    @Test("часы, переведённые назад посреди ожидания, не показывают отрицательное время")
    func elapsedTextNeverGoesNegative() {
        #expect(ModelsLibraryLogic.elapsedText(-42) == "0:00 elapsed")
    }

    // MARK: - Пустое состояние

    @Test("без установленных моделей раздел это сообщает")
    func emptyLibraryIsDetected() {
        #expect(!ModelsLibraryLogic.hasAnyInstalledModel(ModelsLibraryLogic.rows(installed: [])))
        #expect(ModelsLibraryLogic.hasAnyInstalledModel(ModelsLibraryLogic.rows(installed: [parakeet])))
    }

    @Test("сообщение о пустой библиотеке обещает, что остальное не потеряно")
    func emptyStateReassures() {
        #expect(!ModelsLibraryLogic.emptyStateTitle.isEmpty)
        #expect(ModelsLibraryLogic.emptyStateExplanation.contains("nothing else you set up was lost"))
    }

    // MARK: - Размер и предупреждение

    @Test("размер модели показывается человекочитаемо")
    func sizeIsHumanReadable() {
        let text = ModelsLibraryLogic.sizeText(parakeet)

        #expect(text.contains("MB") || text.contains("GB"))
    }

    @Test("суммарный вес библиотеки форматируется тем же путём, что и вес одной модели (R14, AC13)")
    func totalSizeUsesTheSameFormattingAsSingleModelSize() {
        #expect(ModelsLibraryLogic.totalSizeText(parakeet.approximateTotalSizeBytes)
            == ModelsLibraryLogic.sizeText(parakeet))
    }

    @Test("пустая библиотека показывает ноль, а не пустоту")
    func emptyLibraryTotalSizeIsNotBlank() {
        #expect(!ModelsLibraryLogic.totalSizeText(0).isEmpty)
    }

    @Test("удаление активной модели предупреждает, что диктовка перестанет работать (AC6)")
    func removingTheActiveModelWarnsAboutDictation() {
        let warning = ModelsLibraryLogic.removalWarning(for: parakeet, isActive: true, installed: [parakeet])

        #expect(warning.contains("stops dictation"))
        #expect(warning.contains("history"), "человек должен знать, что история остаётся")
    }

    @Test("удаление активной модели предупреждает и про очередь файлов")
    func removingTheActiveModelWarnsAboutTheFileQueue() {
        // Очередь файлов, ссылок и записей созвонов работает на активной модели, и часть её
        // работы (папка-наблюдатель, пункт Services) идёт без открытого окна — о её остановке
        // человек иначе узнал бы только по молчанию.
        let warning = ModelsLibraryLogic.removalWarning(for: otherModel, isActive: true, installed: [otherModel])

        #expect(warning.contains("files and links"))
        #expect(warning.contains("watched folders"))
    }

    @Test("удаление не-активной модели предупреждает мягче")
    func removingANonActiveModelIsLessAlarming() {
        let warning = ModelsLibraryLogic.removalWarning(
            for: otherModel,
            isActive: false,
            installed: [parakeet, otherModel]
        )

        #expect(!warning.contains("stops dictation"))
        #expect(warning.contains(otherModel.displayName))
    }

    @Test("удаление активной модели предлагает выбрать другую установленную (R12)")
    func removingTheActiveModelSuggestsAReplacement() {
        let warning = ModelsLibraryLogic.removalWarning(
            for: parakeet,
            isActive: true,
            installed: [parakeet, otherModel]
        )

        #expect(warning.contains(otherModel.displayName))
    }

    @Test("удаление последней установленной модели не выдумывает замену")
    func removingTheLastInstalledModelSuggestsNothing() {
        let warning = ModelsLibraryLogic.removalWarning(for: parakeet, isActive: true, installed: [parakeet])

        #expect(!warning.contains(otherModel.displayName))
    }

    // MARK: - Общий язык с онбордингом

    @Test("загрузка из библиотеки говорит теми же словами, что и онбординг")
    func libraryAndOnboardingSpeakTheSameLanguage() {
        let blockedInLibrary = ModelDownloadStepLogic.failure(for: .networkBlocked(reason: "tls"))

        #expect(!blockedInLibrary.canRetry, "две разные реакции на одну неполадку — это два разных продукта")
        #expect(ModelDownloadStepLogic.phaseText(.compiling).contains("Preparing"))
    }

    // MARK: - Тон статуса загрузки

    /// `SemanticTone` не `Equatable` — сверяем через `if case`, как в `HistoryViewModelTests`.
    @Test("идущая загрузка красится второстепенным тоном")
    func runningDownloadUsesSecondaryTone() {
        let tone = ModelsLibraryLogic.downloadStatusTone(for: .running(phase: .listing, fraction: 0.3))

        if case .secondary = tone {
            // ожидаемый тон
        } else {
            Issue.record("ожидался тон .secondary")
        }
    }

    @Test("сорвавшаяся загрузка красится тревогой")
    func failedDownloadUsesDangerTone() {
        let tone = ModelsLibraryLogic.downloadStatusTone(for: .failed(message: "boom", canRetry: true))

        if case .danger = tone {
            // ожидаемый тон
        } else {
            Issue.record("ожидался тон .danger")
        }
    }

    // MARK: - Состояние загрузки по строкам (Pitfall 5)

    @Test("своя загрузка идёт — строка показывает свой прогресс")
    func rowShowsItsOwnRunningDownload() {
        let states: [String: ModelDownloadState] = [
            parakeet.identifier: .running(phase: .listing, fraction: 0.4)
        ]

        let state = ModelsLibraryLogic.downloadState(for: parakeet.identifier, in: states)

        guard case .running(_, let fraction) = state else {
            Issue.record("ожидалось .running")
            return
        }
        #expect(fraction == 0.4)
    }

    @Test("чужая загрузка идёт — строка её не показывает")
    func rowDoesNotShowAnotherRowsRunningDownload() {
        let states: [String: ModelDownloadState] = [
            otherModel.identifier: .running(phase: .listing, fraction: 0.4)
        ]

        let state = ModelsLibraryLogic.downloadState(for: parakeet.identifier, in: states)

        #expect(state == .idle)
    }

    @Test("своя загрузка упала — строка показывает свою ошибку")
    func rowShowsItsOwnFailure() {
        let states: [String: ModelDownloadState] = [
            parakeet.identifier: .failed(message: "boom", canRetry: true)
        ]

        let state = ModelsLibraryLogic.downloadState(for: parakeet.identifier, in: states)

        #expect(state == .failed(message: "boom", canRetry: true))
    }

    @Test("чужая загрузка упала — ошибка модели A не появляется в строке B")
    func rowDoesNotShowAnotherRowsFailure() {
        let states: [String: ModelDownloadState] = [
            otherModel.identifier: .failed(message: "boom", canRetry: true)
        ]

        let state = ModelsLibraryLogic.downloadState(for: parakeet.identifier, in: states)

        #expect(state == .idle)
    }

    // MARK: - Переключение активной модели доходит до конвейера

    /// Дефект, который это закрывает: раздел писал идентификатор активной модели прямо в
    /// `AppPreferences` и никогда не звал `AppEnvironment.switchModel(to:)`. Бейдж «active»
    /// переезжал, действия строки менялись — а конвейер продолжал диктовать прежней моделью
    /// до перезапуска приложения. Юнит-тесты при этом были зелёные: они проверяли куски по
    /// отдельности, а не то, что куски соединены.
    ///
    /// Единственная защита от повторения — чтобы «забыли подключить» **шумело**. Дефолт
    /// обязан быть отказом, а не молчаливым успехом: вью, созданная без проводки, честно
    /// говорит, что переключение недоступно, вместо того чтобы делать вид, будто сработало.
    @Test("вью без проводки не делает вид, что переключила модель, а честно отказывает")
    @MainActor
    func unwiredViewRefusesToSwitchInsteadOfPretending() async {
        let view = ModelsLibraryView()

        let outcome = await view.switchModel(parakeet)

        guard case .prepareFailed = outcome else {
            Issue.record("дефолт обязан быть отказом, а не \(outcome) — иначе непроводка молчит")
            return
        }
    }

    @Test("недоступное действие несёт непустое объяснение, а не гасится молча")
    func unavailableActionCarriesAReason() {
        let duringRecording = ModelsLibraryLogic.makeActiveAvailability(isRecording: true)
        let idle = ModelsLibraryLogic.makeActiveAvailability(isRecording: false)

        #expect(duringRecording.unavailabilityReason?.isEmpty == false)
        #expect(idle.unavailabilityReason == nil)
    }
}

/// Выбор языка в карточке модели — отдельным сьютом по той же причине, что и соседние:
/// тело `ModelsLibraryLogicTests` уже у предела swiftlint по длине.
@Suite("Выбор языка в библиотеке моделей")
struct ModelsLibraryLanguageTests {
    @Test("пикер языка показывается у моделей, которым есть что предложить")
    func languagePickerIsShownWhereThereIsAChoice() {
        #expect(ModelsLibraryLogic.isLanguageSelectable(.whisperLargeV3Turbo))
        #expect(ModelsLibraryLogic.isLanguageSelectable(.parakeetTDTv3Int8Catalogued))
    }

    @Test("у одноязычной модели и у движка без параметра языка пикера нет")
    func languagePickerIsHiddenWhereTheChoiceHasNoEffect() {
        #expect(!ModelsLibraryLogic.isLanguageSelectable(.parakeetTdtCtc110m))
        #expect(!ModelsLibraryLogic.isLanguageSelectable(.senseVoiceSmallInt8))
    }
}
