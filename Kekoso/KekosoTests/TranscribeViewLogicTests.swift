//
//  TranscribeViewLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики раздела `Transcribe` (`TranscribeViewLogic`): приём и отклонение файлов
/// перетаскиванием/выбором (R1, R4, R5 UI-фильтр, AC1, AC5) и отображение строки очереди (R9,
/// AC13).
@Suite("Раздел Transcribe (TranscribeViewLogic)")
struct TranscribeViewLogicTests {
    private let supported = ["mp3", "m4a", "wav", "mov", "mp4"]

    // MARK: - Приём и отклонение файлов

    @Test("одиночный поддерживаемый файл принимается без отказа")
    func singleSupportedFileIsAccepted() {
        let url = URL(fileURLWithPath: "/tmp/podcast.mp3")

        let outcome = TranscribeViewLogic.evaluate([url], supportedExtensions: supported)

        #expect(outcome.accepted == [url])
        #expect(outcome.rejectionMessage == nil)
    }

    @Test("несколько поддерживаемых файлов принимаются все сразу (R4)")
    func severalSupportedFilesAreAllAcceptedTogether() {
        let urls = [
            URL(fileURLWithPath: "/tmp/a.mp3"),
            URL(fileURLWithPath: "/tmp/b.m4a"),
            URL(fileURLWithPath: "/tmp/c.mov")
        ]

        let outcome = TranscribeViewLogic.evaluate(urls, supportedExtensions: supported)

        #expect(outcome.accepted == urls)
        #expect(outcome.rejectionMessage == nil)
    }

    @Test("неподдерживаемый файл отклоняется до постановки в очередь (AC5)")
    func unsupportedFileIsRejectedBeforeQueueing() {
        let url = URL(fileURLWithPath: "/tmp/movie.zip")

        let outcome = TranscribeViewLogic.evaluate([url], supportedExtensions: supported)

        #expect(outcome.accepted.isEmpty)
        #expect(outcome.rejectionMessage != nil)
    }

    @Test("текст отказа называет отклонённый файл и поддерживаемые форматы")
    func rejectionMessageNamesFileAndSupportedFormats() throws {
        let url = URL(fileURLWithPath: "/tmp/movie.zip")

        let outcome = TranscribeViewLogic.evaluate([url], supportedExtensions: supported)

        let message = try #require(outcome.rejectionMessage)
        #expect(message.contains("movie.zip"))
        for format in supported {
            #expect(message.contains(format), "текст отказа должен называть формат \(format)")
        }
    }

    @Test("текст отказа не говорит просто «формат не поддерживается» без списка форматов")
    func rejectionMessageIsNotBareGenericText() {
        let url = URL(fileURLWithPath: "/tmp/movie.zip")

        let message = TranscribeViewLogic.rejectionMessage(for: [url], supportedExtensions: supported)

        // Молчаливый отказ — анти-паттерн проекта: без перечисленных форматов текст ничем
        // не отличался бы от общего «что-то не так».
        #expect(message.contains(","), "форматы должны быть перечислены, а не свёрнуты в общую фразу")
    }

    @Test("в смешанной пачке поддерживаемые принимаются, а неподдерживаемые отклоняются с сообщением")
    func mixedBatchAcceptsSupportedAndRejectsTheRest() {
        let good = URL(fileURLWithPath: "/tmp/a.mp3")
        let bad = URL(fileURLWithPath: "/tmp/b.zip")

        let outcome = TranscribeViewLogic.evaluate([good, bad], supportedExtensions: supported)

        #expect(outcome.accepted == [good])
        #expect(outcome.rejectionMessage?.contains("b.zip") == true)
    }

    @Test("несколько неподдерживаемых файлов называются оба в тексте отказа")
    func multipleRejectedFilesAreAllNamed() {
        let first = URL(fileURLWithPath: "/tmp/a.zip")
        let second = URL(fileURLWithPath: "/tmp/b.txt")

        let message = TranscribeViewLogic.rejectionMessage(for: [first, second], supportedExtensions: supported)

        #expect(message.contains("a.zip"))
        #expect(message.contains("b.txt"))
    }

    @Test("проверка формата регистронезависима")
    func formatCheckIsCaseInsensitive() {
        let url = URL(fileURLWithPath: "/tmp/Track.MP3")

        #expect(TranscribeViewLogic.isSupported(url, extensions: supported))
    }

    @Test("файл без расширения не проходит проверку")
    func fileWithoutExtensionIsNotSupported() {
        let url = URL(fileURLWithPath: "/tmp/no-extension")

        #expect(!TranscribeViewLogic.isSupported(url, extensions: supported))
    }

    // MARK: - Заголовок строки очереди

    @Test("заголовок строки для файла — имя файла")
    func displayNameForFileSourceIsFileName() {
        let source = JobSource.file(URL(fileURLWithPath: "/tmp/podcast.mp3"))

        #expect(TranscribeViewLogic.displayName(for: source) == "podcast.mp3")
    }

    @Test("заголовок строки для ссылки — сама ссылка")
    func displayNameForLinkSourceIsTheLinkItself() {
        let link = URL(string: "https://youtube.com/watch?v=abc")!
        let source = JobSource.link(link)

        #expect(TranscribeViewLogic.displayName(for: source) == link.absoluteString)
    }

    // MARK: - Текст состояния

    @Test("waiting показывает текст ожидания")
    func waitingStateShowsWaitingText() {
        #expect(TranscribeViewLogic.statusText(for: .waiting) == "Waiting")
    }

    @Test("preparing и running показывают разные тексты фазы")
    func preparingAndRunningShowDifferentPhaseText() {
        let preparing = TranscribeViewLogic.statusText(for: .preparing(0.3))
        let running = TranscribeViewLogic.statusText(for: .running(0.3))

        #expect(preparing != running)
    }

    @Test("причина отказа живёт отдельной строкой, а поле статуса говорит коротко «Failed»")
    func failureReasonIsSeparateFromStatusText() {
        let reason = "This file format is not supported."

        // В узком поле статуса длинная причина рвалась многоточием там, где начиналось
        // полезное, — поэтому она переехала под имя файла отдельной строкой.
        #expect(TranscribeViewLogic.statusText(for: .failed(reason)) == "Failed")
        #expect(TranscribeViewLogic.failureReason(for: .failed(reason)) == reason)
    }

    @Test("у состояний, кроме failed, причины отказа нет")
    func nonFailedStatesHaveNoFailureReason() {
        for state in [JobState.waiting, .preparing(0.3), .running(0.3), .done, .cancelled] {
            #expect(TranscribeViewLogic.failureReason(for: state) == nil)
        }
    }

    @Test("cancelled и done различимы по тексту")
    func cancelledAndDoneAreDistinguishable() {
        #expect(TranscribeViewLogic.statusText(for: .cancelled) != TranscribeViewLogic.statusText(for: .done))
    }

    // MARK: - Прогресс (R9, AC13)

    @Test("waiting не показывает прогресс — задача ещё не началась")
    func waitingHasNoProgress() {
        #expect(TranscribeViewLogic.progressFraction(for: .waiting) == nil)
    }

    @Test("preparing(0) и preparing(1) занимают первую половину шкалы")
    func preparingOccupiesFirstHalfOfTheScale() {
        #expect(TranscribeViewLogic.progressFraction(for: .preparing(0)) == 0)
        #expect(TranscribeViewLogic.progressFraction(for: .preparing(1)) == 0.5)
    }

    @Test("running(0) и running(1) занимают вторую половину шкалы")
    func runningOccupiesSecondHalfOfTheScale() {
        #expect(TranscribeViewLogic.progressFraction(for: .running(0)) == 0.5)
        #expect(TranscribeViewLogic.progressFraction(for: .running(1)) == 1)
    }

    @Test("переход preparing → running не двигает прогресс назад")
    func transitionFromPreparingToRunningNeverGoesBackwards() throws {
        let endOfPreparing = try #require(TranscribeViewLogic.progressFraction(for: .preparing(1)))
        let startOfRunning = try #require(TranscribeViewLogic.progressFraction(for: .running(0)))

        #expect(startOfRunning >= endOfPreparing, "прогресс не должен замирать или скакать назад на границе фаз")
    }

    @Test("done не показывает прогресс — работа кончилась, полосе с бликом там не место")
    func doneShowsNoProgress() {
        #expect(TranscribeViewLogic.progressFraction(for: .done) == nil)
    }

    @Test("failed и cancelled не показывают прогресс")
    func failedAndCancelledShowNoProgress() {
        #expect(TranscribeViewLogic.progressFraction(for: .failed("boom")) == nil)
        #expect(TranscribeViewLogic.progressFraction(for: .cancelled) == nil)
    }

    @Test("ни одно терминальное состояние не показывает прогресс")
    func noTerminalStateShowsProgress() {
        for state in [JobState.done, .failed("boom"), .cancelled] {
            #expect(TranscribeViewLogic.progressFraction(for: state) == nil)
        }
    }

    // MARK: - Отмена (R9, AC9)

    @Test("активные фазы допускают отмену")
    func activePhasesAllowCancellation() {
        #expect(TranscribeViewLogic.isCancellable(.waiting))
        #expect(TranscribeViewLogic.isCancellable(.preparing(0.2)))
        #expect(TranscribeViewLogic.isCancellable(.running(0.6)))
    }

    @Test("терминальные состояния не допускают отмену")
    func terminalStatesDoNotAllowCancellation() {
        #expect(!TranscribeViewLogic.isCancellable(.done))
        #expect(!TranscribeViewLogic.isCancellable(.failed("boom")))
        #expect(!TranscribeViewLogic.isCancellable(.cancelled))
    }

    // MARK: - Текст состояния с источником (R22, AC19)

    @Test("preparing у ссылки показывает Downloading — отдельно от Preparing файла")
    func preparingLinkShowsDownloading() {
        let link = JobSource.link(URL(string: "https://youtube.com/watch?v=abcdefghijk")!)
        let file = JobSource.file(URL(fileURLWithPath: "/tmp/a.mp3"))

        let linkText = TranscribeViewLogic.statusText(for: .preparing(0.2), source: link)
        let fileText = TranscribeViewLogic.statusText(for: .preparing(0.2), source: file)

        #expect(linkText == "Downloading")
        #expect(linkText != fileText)
    }

    @Test("running у ссылки и у файла показывают один и тот же текст — распознавание локальное в обоих случаях")
    func runningIsTheSameTextForLinkAndFile() {
        let link = JobSource.link(URL(string: "https://youtube.com/watch?v=abcdefghijk")!)
        let file = JobSource.file(URL(fileURLWithPath: "/tmp/a.mp3"))

        #expect(
            TranscribeViewLogic.statusText(for: .running(0.5), source: link)
                == TranscribeViewLogic.statusText(for: .running(0.5), source: file)
        )
    }

    @Test("waiting, done, failed и cancelled не зависят от источника")
    func nonPreparingStatesDoNotDependOnSource() {
        let link = JobSource.link(URL(string: "https://youtube.com/watch?v=abcdefghijk")!)
        let file = JobSource.file(URL(fileURLWithPath: "/tmp/a.mp3"))

        for state: JobState in [.waiting, .done, .failed("boom"), .cancelled] {
            let base = TranscribeViewLogic.statusText(for: state)
            #expect(TranscribeViewLogic.statusText(for: state, source: link) == base)
            #expect(TranscribeViewLogic.statusText(for: state, source: file) == base)
        }
    }

    // MARK: - Поле ссылки: разбор (R18, AC18, AC20)

    @Test("валидная ссылка на видео принимается как URL")
    func validVideoLinkIsAccepted() throws {
        let submission = TranscribeViewLogic.linkSubmission(for: "https://youtube.com/watch?v=dQw4w9WgXcQ")

        guard case .accepted(let url) = submission else {
            Issue.record("ожидался .accepted")
            return
        }
        #expect(url.absoluteString == "https://youtube.com/watch?v=dQw4w9WgXcQ")
    }

    @Test("пробелы по краям вставленной ссылки не мешают разбору")
    func surroundingWhitespaceDoesNotBreakParsing() {
        let submission = TranscribeViewLogic.linkSubmission(for: "  https://youtu.be/dQw4w9WgXcQ  ")

        guard case .accepted = submission else {
            Issue.record("ожидался .accepted")
            return
        }
    }

    @Test("ссылка на плейлист без видео отклоняется с собственным текстом")
    func playlistWithoutVideoIsRejected() throws {
        let submission = TranscribeViewLogic.linkSubmission(for: "https://youtube.com/playlist?list=PL123")

        guard case .rejected(let message) = submission else {
            Issue.record("ожидался .rejected")
            return
        }
        #expect(message.contains("playlist"))
    }

    @Test("ссылка не на YouTube отклоняется с текстом, отличным от плейлиста и мусора")
    func nonYouTubeLinkIsRejectedDistinctly() throws {
        let notYouTube = TranscribeViewLogic.linkSubmission(for: "https://vimeo.com/12345")
        let playlist = TranscribeViewLogic.linkSubmission(for: "https://youtube.com/playlist?list=PL123")
        let garbage = TranscribeViewLogic.linkSubmission(for: "not a link at all")

        guard case .rejected(let notYouTubeMessage) = notYouTube,
              case .rejected(let playlistMessage) = playlist,
              case .rejected(let garbageMessage) = garbage else {
            Issue.record("ожидались три .rejected")
            return
        }
        // Три разных проблемы — три разных текста (Done задачи 21/22), не общее «ссылка не подходит».
        #expect(notYouTubeMessage != playlistMessage)
        #expect(notYouTubeMessage != garbageMessage)
        #expect(playlistMessage != garbageMessage)
    }

    @Test("мусор в поле отклоняется, а не падает")
    func garbageInputIsRejectedNotCrashing() {
        let submission = TranscribeViewLogic.linkSubmission(for: "")

        guard case .rejected = submission else {
            Issue.record("ожидался .rejected")
            return
        }
    }

    // MARK: - Тексты отказов YouTube-загрузки (R23, AC20, AC21)

    @Test("возрастное, региональное, live и отсутствие сети дают разные тексты")
    func distinctYouTubeFailuresHaveDistinctTexts() {
        let errors: [YouTubeAudioSourceError] = [
            .ageRestricted,
            .regionBlocked,
            .liveStream,
            .network(reason: "offline"),
            .videoPrivate,
            .videoUnavailable,
            .membersOnly,
            .noAudioStream,
            .damagedDownload,
            .invalidLink,
            .extraction(reason: "boom")
        ]
        let messages = errors.map { YouTubeFailureText.message(for: $0) }

        // Каждый исход даёт свой текст — ни один не схлопнут в общее «не удалось скачать»
        // (прямой запрет в Done задачи 22).
        #expect(Set(messages).count == messages.count)
        for message in messages {
            #expect(message != "Something went wrong")
            #expect(!message.isEmpty)
        }
    }

    @Test("отсутствие сети называет сеть и предлагает повтор (AC21)")
    func networkFailureMentionsNetworkAndRetry() {
        let message = YouTubeFailureText.message(for: .network(reason: "offline"))
        let mentionsNetwork = message.localizedCaseInsensitiveContains("connection")
            || message.localizedCaseInsensitiveContains("internet")

        #expect(mentionsNetwork)
        #expect(message.localizedCaseInsensitiveContains("try again"))
    }

    @Test("текст сетевой ошибки не показывает служебный reason напрямую пользователю")
    func networkFailureDoesNotLeakRawReason() {
        let message = YouTubeFailureText.message(for: .network(reason: "URLError -1009"))

        #expect(!message.contains("URLError"))
    }

    @Test("возрастное ограничение и региональная блокировка различимы (AC20)")
    func ageRestrictedAndRegionBlockedAreDistinguishable() {
        let ageRestricted = YouTubeFailureText.message(for: .ageRestricted)
        let regionBlocked = YouTubeFailureText.message(for: .regionBlocked)
        let liveStream = YouTubeFailureText.message(for: .liveStream)

        #expect(ageRestricted != regionBlocked)
        #expect(ageRestricted != liveStream)
        #expect(regionBlocked != liveStream)
    }

    // MARK: - Выбор языка на файл (R12, Task 25)

    @Test("язык можно менять только у ожидающей задачи")
    func languageIsEditableOnlyWhileWaiting() {
        #expect(TranscribeViewLogic.isLanguageEditable(.waiting))
        #expect(!TranscribeViewLogic.isLanguageEditable(.preparing(0.2)))
        #expect(!TranscribeViewLogic.isLanguageEditable(.running(0.5)))
        #expect(!TranscribeViewLogic.isLanguageEditable(.done))
        #expect(!TranscribeViewLogic.isLanguageEditable(.failed("x")))
        #expect(!TranscribeViewLogic.isLanguageEditable(.cancelled))
    }
}

/// Тесты порядка строк на экране — отдельным сьютом по той же причине, что и удаление строки
/// ниже: тело `TranscribeViewLogicTests` держится на границе базового долга swiftlint.
@Suite("Порядок показа очереди (TranscribeViewLogic)")
struct TranscribeViewLogicOrderTests {
    @Test("на экране свежая задача стоит первой, а поставленная раньше — ниже")
    func newestJobIsShownFirst() {
        let first = TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/a.mp3")))
        let second = TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/b.mp3")))
        let third = TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/c.mp3")))

        let shown = TranscribeViewLogic.displayOrder([first, second, third])

        #expect(shown.map(\.id) == [third.id, second.id, first.id])
    }

    @Test("порядок показа не меняет порядок работы — очередь по-прежнему берёт поставленную первой")
    func displayOrderDoesNotChangeExecutionOrder() {
        let first = TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/a.mp3")))
        let second = TranscriptionJob(source: .file(URL(fileURLWithPath: "/tmp/b.mp3")))
        let jobs = [first, second]

        _ = TranscribeViewLogic.displayOrder(jobs)

        // Разворачивается копия для экрана; сам массив очереди и её выбор следующей задачи
        // остаются прежними — иначе последний брошенный файл лез бы вперёд ожидающих.
        #expect(jobs.map(\.id) == [first.id, second.id])
        #expect(TranscriptionQueueLogic.nextJob(in: jobs)?.id == first.id)
    }

    @Test("пустой список остаётся пустым")
    func displayOrderOfEmptyListIsEmpty() {
        #expect(TranscribeViewLogic.displayOrder([]).isEmpty)
    }
}

/// Тесты правила «какую строку очереди можно убрать из списка» — отдельным сьютом, чтобы тело
/// `TranscribeViewLogicTests` оставалось в пределах базового долга swiftlint.
@Suite("Удаление строки очереди (TranscribeViewLogic)")
struct TranscribeViewLogicRemovalTests {
    @Test("завершённую строку можно убрать из списка")
    func terminalRowsAreRemovable() {
        #expect(TranscribeViewLogic.isRemovable(.done))
        #expect(TranscribeViewLogic.isRemovable(.failed("This file format is not supported.")))
        #expect(TranscribeViewLogic.isRemovable(.cancelled))
    }

    @Test("идущую и ждущую строку убрать нельзя — их отменяют, а не удаляют")
    func activeRowsAreNotRemovable() {
        #expect(!TranscribeViewLogic.isRemovable(.waiting))
        #expect(!TranscribeViewLogic.isRemovable(.preparing(0.5)))
        #expect(!TranscribeViewLogic.isRemovable(.running(0.5)))
    }

    @Test("крестик и Cancel никогда не показываются на одной строке")
    func removeAndCancelAreNeverShownTogether() {
        for state in [JobState.waiting, .preparing(0.5), .running(0.5), .done, .failed("boom"), .cancelled] {
            #expect(
                TranscribeViewLogic.isRemovable(state) != TranscribeViewLogic.isCancellable(state),
                "состояние \(state) даёт обе кнопки сразу или ни одной"
            )
        }
    }
}
