//
//  FolderWatchLogicTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики наблюдателя за папкой (`FolderWatchLogic`) — отсев временных имён,
/// стабилизация размера и схлопывание дубликатов событий (Task 23, R24 частично, R26, AC24,
/// AC26). Ничего из этого не трогает файловую систему: на вход — уже прочитанные имена и
/// размеры, на выход — решение.
@Suite("Логика наблюдателя за папкой (FolderWatchLogic)")
struct FolderWatchLogicTests {

    // MARK: - Временные имена

    @Test(
        "временные суффиксы загрузчиков распознаются",
        arguments: ["movie.mp4.part", "clip.mov.crdownload", "audio.mp3.download"]
    )
    func temporaryDownloaderSuffixesAreRecognized(_ filename: String) {
        #expect(FolderWatchLogic.isTemporaryName(filename))
    }

    @Test("имя с точки в начале — временное")
    func dotfileIsTemporary() {
        #expect(FolderWatchLogic.isTemporaryName(".DS_Store"))
        #expect(FolderWatchLogic.isTemporaryName(".hidden-copy.mp3"))
    }

    @Test("суффикс сравнивается без учёта регистра")
    func temporarySuffixIsCaseInsensitive() {
        #expect(FolderWatchLogic.isTemporaryName("movie.mp4.PART"))
        #expect(FolderWatchLogic.isTemporaryName("movie.mp4.CrDownload"))
    }

    @Test(
        "обычные медиафайлы временными не считаются",
        arguments: ["lecture.mp3", "movie.mp4", "podcast.m4a", "no-extension"]
    )
    func ordinaryMediaNamesAreNotTemporary(_ filename: String) {
        #expect(!FolderWatchLogic.isTemporaryName(filename))
    }

    // MARK: - Дедупликация событий одного колбэка

    @Test("повторяющиеся пути в одном колбэке схлопываются в один, порядок первого появления сохраняется")
    func duplicatePathsInSingleCallbackAreCollapsed() {
        let paths = ["/watch/a.mp3", "/watch/b.mp3", "/watch/a.mp3", "/watch/a.mp3"]

        let deduplicated = FolderWatchLogic.deduplicatedPaths(paths)

        #expect(deduplicated == ["/watch/a.mp3", "/watch/b.mp3"])
    }

    @Test("пустой список путей остаётся пустым")
    func emptyPathListStaysEmpty() {
        #expect(FolderWatchLogic.deduplicatedPaths([]).isEmpty)
    }

    // MARK: - Стабилизация размера

    @Test("файл, замеченный впервые, ещё не стабилизирован")
    func firstSightingIsNotYetStabilized() {
        let outcome = FolderWatchLogic.pollSize(100, previous: nil)

        guard case .stillWriting(let track) = outcome else {
            Issue.record("ожидалось .stillWriting")
            return
        }
        #expect(track.lastSize == 100)
        #expect(track.stableChecks == 1)
    }

    @Test("размер, меняющийся между проверками, — файл ещё пишется")
    func growingSizeKeepsWriting() {
        let first = FolderWatchLogic.pollSize(100, previous: nil)
        guard case .stillWriting(let firstTrack) = first else {
            Issue.record("ожидалось .stillWriting")
            return
        }

        let second = FolderWatchLogic.pollSize(250, previous: firstTrack)

        guard case .stillWriting(let secondTrack) = second else {
            Issue.record("ожидалось .stillWriting")
            return
        }
        #expect(secondTrack.lastSize == 250)
        #expect(secondTrack.stableChecks == 1)
    }

    @Test("размер, совпавший меньше требуемого числа раз подряд, — ещё пишется")
    func sizeStableFewerThanRequiredTimesKeepsWriting() {
        let first = FolderWatchLogic.pollSize(500, previous: nil)
        guard case .stillWriting(let firstTrack) = first else {
            Issue.record("ожидалось .stillWriting")
            return
        }

        let second = FolderWatchLogic.pollSize(500, previous: firstTrack)

        guard case .stillWriting(let secondTrack) = second else {
            Issue.record("ожидалось .stillWriting")
            return
        }
        #expect(secondTrack.stableChecks < FolderWatchLogic.requiredStableChecks)
    }

    @Test("размер, совпавший требуемое число раз подряд, — файл дописан")
    func sizeStableRequiredTimesInARowStabilizes() {
        var previous: FolderWatchLogic.SizeTrack?
        var outcome: FolderWatchLogic.StabilizationOutcome = .stillWriting(.init(lastSize: 0, stableChecks: 0))

        for _ in 0..<FolderWatchLogic.requiredStableChecks {
            outcome = FolderWatchLogic.pollSize(500, previous: previous)
            if case .stillWriting(let track) = outcome {
                previous = track
            }
        }

        #expect(outcome == .stabilized)
    }

    @Test("совпадение размера, случившееся раньше срока, не копит фальшивую серию после реального изменения")
    func earlyMatchDoesNotSurviveARealChange() {
        let first = FolderWatchLogic.pollSize(500, previous: nil)
        guard case .stillWriting(let firstTrack) = first else {
            Issue.record("ожидалось .stillWriting")
            return
        }
        let second = FolderWatchLogic.pollSize(500, previous: firstTrack)
        guard case .stillWriting(let secondTrack) = second else {
            Issue.record("ожидалось .stillWriting")
            return
        }
        #expect(secondTrack.stableChecks == 2)

        // Пауза между двумя порциями записи: размер снова меняется до истечения требуемой
        // серии совпадений — счётчик обязан сброситься, а не продолжить копить.
        let third = FolderWatchLogic.pollSize(900, previous: secondTrack)

        guard case .stillWriting(let thirdTrack) = third else {
            Issue.record("ожидалось .stillWriting")
            return
        }
        #expect(thirdTrack.lastSize == 900)
        #expect(thirdTrack.stableChecks == 1)
    }

    // MARK: - Отбор по формату (isSupportedMedia)

    @Test("медиафайл поддерживаемого формата проходит фильтр")
    func supportedMediaPassesTheFilter() {
        #expect(FolderWatchLogic.isSupportedMedia("lecture.mp3"))
        #expect(FolderWatchLogic.isSupportedMedia("interview.wav"))
        #expect(FolderWatchLogic.isSupportedMedia("screencast.mp4"))
    }

    @Test("расширение сверяется без учёта регистра")
    func extensionComparisonIsCaseInsensitive() {
        #expect(FolderWatchLogic.isSupportedMedia("LECTURE.MP3"))
        #expect(FolderWatchLogic.isSupportedMedia("Recording.M4A"))
    }

    @Test("картинки, архивы и прочий мусор из папки фильтр не проходят")
    func unsupportedFilesDoNotPassTheFilter() {
        #expect(!FolderWatchLogic.isSupportedMedia("Снимок экрана 2026-01-31.png"))
        #expect(!FolderWatchLogic.isSupportedMedia("IMG_20260708_211802.jpg"))
        #expect(!FolderWatchLogic.isSupportedMedia("iloveimg-converted.zip"))
        #expect(!FolderWatchLogic.isSupportedMedia("notes.pdf"))
    }

    @Test("файл без расширения фильтр не проходит")
    func fileWithoutExtensionDoesNotPassTheFilter() {
        #expect(!FolderWatchLogic.isSupportedMedia("Makefile"))
    }

    // MARK: - Решение по одному пути (decide)

    @Test("файл чужого формата игнорируется, а не ставится в очередь ради отказа")
    func unsupportedFormatIsIgnoredInsteadOfEnqueued() {
        // В выбранной папке лежит всё подряд. Скриншот, поставленный в очередь ради строки
        // «This file format is not supported», — мусор в списке задач, а не полезный отказ:
        // этот файл никто не приносил.
        let decision = FolderWatchLogic.decide(
            filename: "Снимок экрана 2026-01-31 в 18.08.26.png",
            size: 500_000,
            state: nil
        )

        #expect(decision == .ignore)
    }

    @Test("чужой формат игнорируется даже когда размер давно устоялся")
    func unsupportedFormatStaysIgnoredAcrossRepeatedChecks() {
        var state: FolderWatchLogic.PathState?

        for _ in 0..<(FolderWatchLogic.requiredStableChecks + 2) {
            let decision = FolderWatchLogic.decide(filename: "archive.zip", size: 1_024, state: state)
            #expect(decision == .ignore)
            if case .keepTracking(let next) = decision {
                state = next
            }
        }
    }

    @Test("временное имя игнорируется до всякой проверки размера")
    func temporaryNameIsIgnoredBeforeSizeChecks() {
        let decision = FolderWatchLogic.decide(filename: "movie.mp4.part", size: 999, state: nil)

        #expect(decision == .ignore)
    }

    @Test("файл, который ещё пишется, не ставится в очередь")
    func fileStillWritingIsNotEnqueued() {
        let decision = FolderWatchLogic.decide(filename: "lecture.mp3", size: 100, state: nil)

        guard case .keepTracking(let state) = decision else {
            Issue.record("ожидалось .keepTracking")
            return
        }
        guard case .tracking(let track) = state else {
            Issue.record("ожидалось .tracking")
            return
        }
        #expect(track.lastSize == 100)
    }

    @Test("файл со стабилизировавшимся размером ставится в очередь")
    func fileWithStabilizedSizeIsEnqueued() {
        var state: FolderWatchLogic.PathState?
        var lastDecision: FolderWatchLogic.Decision = .ignore

        for _ in 0..<FolderWatchLogic.requiredStableChecks {
            lastDecision = FolderWatchLogic.decide(filename: "lecture.mp3", size: 500_000_000, state: state)
            if case .keepTracking(let next) = lastDecision {
                state = next
            }
        }

        #expect(lastDecision == .enqueue(.queued))
    }

    @Test("после постановки в очередь повторные события той же операции не ставят файл снова")
    func alreadyQueuedFileIsNotEnqueuedAgain() {
        let decision = FolderWatchLogic.decide(filename: "lecture.mp3", size: 500_000_000, state: .queued)

        #expect(decision == .ignore)
    }

    @Test("несколько подряд идущих одинаковых событий на одну операцию сводятся к одной постановке в очередь")
    func repeatedEventsForSameOperationCollapseIntoOneEnqueue() {
        var state: FolderWatchLogic.PathState?
        var enqueuedCount = 0

        // Серия одинаковых по смыслу событий FSEvents на одну и ту же операцию копирования:
        // размер устоялся, но события продолжают приходить (типичное поведение FSEvents).
        let events = Array(repeating: (filename: "lecture.mp3", size: UInt64(500_000_000)), count: 6)
        for event in events {
            let decision = FolderWatchLogic.decide(filename: event.filename, size: event.size, state: state)
            switch decision {
            case .ignore:
                break
            case .keepTracking(let next):
                state = next
            case .enqueue(let next):
                state = next
                enqueuedCount += 1
            }
        }

        #expect(enqueuedCount == 1)
    }

    // MARK: - Обработанные файлы (переживают перезапуск, R27, AC25)

    @Test("файл, которого нет в истории, не считается обработанным")
    func unknownFileIsNotProcessed() {
        let id = FolderWatchLogic.ProcessedFileID(path: "/watch/lecture.mp3", size: 500_000_000)

        #expect(!FolderWatchLogic.isProcessed(id, in: []))
    }

    @Test("файл, добавленный в историю, считается обработанным")
    func recordedFileIsProcessed() {
        let id = FolderWatchLogic.ProcessedFileID(path: "/watch/lecture.mp3", size: 500_000_000)

        let history = FolderWatchLogic.recordProcessed(id, in: [])

        #expect(FolderWatchLogic.isProcessed(id, in: history))
    }

    @Test("тот же путь, но другой размер (файл пересохранён поверх) — не считается обработанным")
    func sameNameDifferentSizeIsNotProcessed() {
        let original = FolderWatchLogic.ProcessedFileID(path: "/watch/lecture.mp3", size: 500_000_000)
        let overwritten = FolderWatchLogic.ProcessedFileID(path: "/watch/lecture.mp3", size: 900_000_000)

        let history = FolderWatchLogic.recordProcessed(original, in: [])

        #expect(!FolderWatchLogic.isProcessed(overwritten, in: history))
    }

    @Test("повторная запись того же id не плодит дубликат в истории")
    func recordingSameIDTwiceDoesNotDuplicate() {
        let id = FolderWatchLogic.ProcessedFileID(path: "/watch/lecture.mp3", size: 500_000_000)

        var history = FolderWatchLogic.recordProcessed(id, in: [])
        history = FolderWatchLogic.recordProcessed(id, in: history)

        #expect(history.count == 1)
    }

    @Test("история обрезается по processedFileHistoryLimit, самые старые записи уходят первыми")
    func historyIsCappedAtLimitEvictingOldestFirst() {
        var history: [FolderWatchLogic.ProcessedFileID] = []
        let overflow = 5
        for index in 0..<(FolderWatchLogic.processedFileHistoryLimit + overflow) {
            let id = FolderWatchLogic.ProcessedFileID(path: "/watch/file-\(index).mp3", size: 1)
            history = FolderWatchLogic.recordProcessed(id, in: history)
        }

        #expect(history.count == FolderWatchLogic.processedFileHistoryLimit)
        // Самые первые записи (0..<overflow) вытеснены — история их не помнит.
        #expect(!FolderWatchLogic.isProcessed(.init(path: "/watch/file-0.mp3", size: 1), in: history))
        #expect(!FolderWatchLogic.isProcessed(.init(path: "/watch/file-\(overflow - 1).mp3", size: 1), in: history))
        // Самая свежая запись остаётся.
        let lastIndex = FolderWatchLogic.processedFileHistoryLimit + overflow - 1
        #expect(FolderWatchLogic.isProcessed(.init(path: "/watch/file-\(lastIndex).mp3", size: 1), in: history))
    }

    // MARK: - Состояние настройки папки (R24, R25)

    @Test("папка без сохранённого пути — не настроена")
    func nilPathIsNotConfigured() {
        #expect(FolderWatchLogic.watchedFolderState(path: nil, isReachable: false) == .notConfigured)
    }

    @Test("сохранённый путь, достижимый на диске, — папка доступна")
    func reachablePathIsAvailable() {
        let state = FolderWatchLogic.watchedFolderState(path: "/Users/test/Podcasts", isReachable: true)

        #expect(state == .available(URL(fileURLWithPath: "/Users/test/Podcasts")))
    }

    @Test("сохранённый путь, недостижимый на диске, — папка недоступна, а не «не настроена»")
    func unreachablePathIsUnavailableNotNotConfigured() {
        let state = FolderWatchLogic.watchedFolderState(path: "/Volumes/External/Podcasts", isReachable: false)

        #expect(state == .unavailable(URL(fileURLWithPath: "/Volumes/External/Podcasts")))
        #expect(state != .notConfigured)
    }
}

/// Тесты персистентности настроек папки-наблюдателя в `AppPreferences` (R24, R25, R27, AC25).
/// Отдельный `@Suite` в этом же файле — тот же тестовый таргет и та же задача, что и у чистой
/// логики выше, но здесь уже проверяется хранение, а не решения без побочных эффектов.
@Suite("Настройки папки-наблюдателя (AppPreferences)")
struct WatchedFolderPreferencesTests {
    /// Изолированный `UserDefaults` на уникальном suite — тот же приём, что в `AppPreferencesTests`.
    private func makeIsolatedDefaults() -> (UserDefaults, () -> Void) {
        let suiteName = "WatchedFolderPreferencesTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Не удалось создать UserDefaults(suiteName:) для теста")
            return (.standard, {})
        }
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test("на чистом хранилище папка не назначена и список обработанных пуст")
    func defaultsToNotConfigured() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let prefs = AppPreferences(defaults: defaults)

        #expect(prefs.watchedFolderPath == nil)
        #expect(prefs.watchedFolderProcessedFiles.isEmpty)
    }

    @Test("путь к папке переживает пересоздание AppPreferences")
    func watchedFolderPathSurvivesRecreation() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.watchedFolderPath = "/Users/test/Podcasts"

        #expect(AppPreferences(defaults: defaults).watchedFolderPath == "/Users/test/Podcasts")
    }

    /// AC25 напрямую: без переживающего перезапуск списка обработанных файлов приложение
    /// обработало бы уже дописанный файл повторно после каждого перезапуска.
    @Test("список обработанных файлов переживает пересоздание AppPreferences (AC25)")
    func processedFilesSurviveRecreation() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let id = FolderWatchLogic.ProcessedFileID(path: "/watch/lecture.mp3", size: 500_000_000)
        var prefs = AppPreferences(defaults: defaults)
        prefs.watchedFolderProcessedFiles = FolderWatchLogic.recordProcessed(id, in: [])

        let reloaded = AppPreferences(defaults: defaults)
        #expect(FolderWatchLogic.isProcessed(id, in: reloaded.watchedFolderProcessedFiles))
    }

    @Test("папку можно отключить — путь сбрасывается в nil и остаётся так после перезапуска")
    func watchedFolderCanBeDisabled() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        var prefs = AppPreferences(defaults: defaults)
        prefs.watchedFolderPath = "/Users/test/Podcasts"
        prefs.watchedFolderPath = nil

        #expect(AppPreferences(defaults: defaults).watchedFolderPath == nil)
    }
}
