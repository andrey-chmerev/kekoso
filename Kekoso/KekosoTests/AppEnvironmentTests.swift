//
//  AppEnvironmentTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты сборки приложения (`AppEnvironment`) в части выбора устройства ввода (R4, AC3).
///
/// `AppEnvironment` создаёт `AppPreferences()` поверх `.standard` — единственного `UserDefaults`,
/// на котором она умеет работать (в отличие от `AppPreferences`, которая инжектируется отдельно
/// в своих тестах). Поэтому каждый тест, который пишет `inputDeviceUID`, обязан вернуть исходное
/// значение через `defer`, иначе он засорит настройки разработчика и следующий прогон (или
/// соседний тест) увидит чужой след. Живой захват микрофона (запуск сессии, ожидание сэмплов от
/// железа) здесь не участвует — такой тест уже флакал, см. заметку в plan.md.
@MainActor
@Suite("Сборка приложения (AppEnvironment) — выбор устройства ввода")
struct AppEnvironmentTests {
    /// Выполняет тело теста с гарантированным восстановлением `inputDeviceUID` в `.standard`
    /// после — тесты не должны зависеть друг от друга и от порядка выполнения.
    private func withRestoredInputDeviceUID<T>(_ body: () throws -> T) rethrows -> T {
        let key = "inputDeviceUID"
        let original = UserDefaults.standard.string(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        return try body()
    }

    @Test("применение выбора устройства пишет его UID в настройки и не падает на недоступном UID")
    func selectingDeviceWritesUIDAndDegradesGracefully() throws {
        try withRestoredInputDeviceUID {
            let environment = AppEnvironment(appState: AppState())

            // UID заведомо не существует в системе — это не ошибка (R9, AC4): резолв
            // деградирует на системное устройство по умолчанию, а не бросает.
            try environment.selectInputDevice(uid: "nonexistent-device-uid-app-environment-test")

            #expect(environment.preferences.inputDeviceUID == "nonexistent-device-uid-app-environment-test")
        }
    }

    // REV-40. Прежний тест здесь сравнивал `environment.availableInputDevices()` с
    // `environment.capture.availableInputDevices()` — то есть прокси с тем же вызовом.
    // Такая проверка зелена при любой детерминированной реализации и не поймала бы даже
    // подмену источника. Настоящий инвариант выражается только через подставной захват,
    // ради чего `AppEnvironment` и принимает его параметром.

    @Test("список устройств приходит именно из захвата приложения, а не из постороннего источника")
    func availableInputDevicesComesFromTheInjectedCapture() {
        let capture = MockAudioCapture(log: CallLog())
        capture.availableDevices = [
            AudioInputDevice(id: 51, uid: "BuiltInMicrophoneDevice", name: "Микрофон MacBook Pro", isDefault: true),
            AudioInputDevice(id: 77, uid: "USB-Interface-2ch", name: "Scarlett 2i2", isDefault: false)
        ]
        let environment = AppEnvironment(appState: AppState(), capture: capture)

        #expect(
            environment.availableInputDevices().map(\.uid) == ["BuiltInMicrophoneDevice", "USB-Interface-2ch"],
            "прокси обязан отдать список захвата как есть — ни отфильтровав, ни переупорядочив"
        )
    }

    @Test("выбор устройства доходит до захвата, а не только до настроек")
    func selectingDeviceReachesTheCapture() throws {
        try withRestoredInputDeviceUID {
            let capture = MockAudioCapture(log: CallLog())
            let environment = AppEnvironment(appState: AppState(), capture: capture)

            try environment.selectInputDevice(uid: "USB-Interface-2ch")

            #expect(capture.selectedDeviceUID == "USB-Interface-2ch", "иначе выбор оседает в настройках")
        }
    }

    @Test("сброс выбора в nil возвращает режим системного устройства по умолчанию")
    func resettingSelectionToNilRestoresSystemDefault() throws {
        try withRestoredInputDeviceUID {
            let environment = AppEnvironment(appState: AppState())

            try environment.selectInputDevice(uid: "some-previously-chosen-device-uid")
            #expect(environment.preferences.inputDeviceUID == "some-previously-chosen-device-uid")

            try environment.selectInputDevice(uid: nil)
            #expect(environment.preferences.inputDeviceUID == nil)
        }
    }

    // MARK: - Исход onDeviceChange посреди записи (DeviceChangeNoticeLogic, REV-2, AC6)
    //
    // `AppEnvironment.capture` не инжектируется — живой захват здесь не подставить, поэтому
    // маршрутизация исхода в панель/`lastError` проверяется на чистой функции напрямую, той же
    // самой, которую вызывает `activateDictation()` изнутри `capture.onDeviceChange`.

    @Test(".resumed доводится до панели ненавязчивой подписью, а не как ошибка")
    func resumedOutcomeProducesAPanelNotice() {
        let outcome = DeviceChangeOutcome.resumed(deviceName: "AirPods Pro")

        #expect(DeviceChangeNoticeLogic.panelNotice(for: outcome)?.contains("AirPods Pro") == true)
        #expect(DeviceChangeNoticeLogic.errorMessage(for: outcome) == nil, ".resumed — не ошибка, lastError не трогаем")
    }

    @Test(".resumed без имени устройства всё равно даёт непустую подпись")
    func resumedOutcomeWithoutDeviceNameStillProducesANotice() {
        let outcome = DeviceChangeOutcome.resumed(deviceName: nil)

        #expect(!(DeviceChangeNoticeLogic.panelNotice(for: outcome) ?? "").isEmpty)
    }

    @Test(".failed продолжает идти в lastError прежним путём, панель не трогаем")
    func failedOutcomeStillProducesAnErrorMessage() {
        let outcome = DeviceChangeOutcome.failed(reason: "the microphone disconnected")

        #expect(DeviceChangeNoticeLogic.errorMessage(for: outcome) == "the microphone disconnected")
        #expect(DeviceChangeNoticeLogic.panelNotice(for: outcome) == nil, ".failed — не повод для подписи на панели")
    }

    @Test("апдейтер отдаётся за протоколом, а его отсутствие не мешает собрать приложение")
    func updaterIsExposedBehindProtocolAndMayBeAbsent() {
        let environment = AppEnvironment(appState: AppState())

        // В тестовом прогоне живой апдейтер намеренно не поднимается: он завёл бы настоящее
        // расписание фоновых проверок на каждую сборку `AppEnvironment`. Ценность проверки
        // в другом — приложение обязано собираться и без него (правило мягкого отсутствия).
        let updates: (any UpdateChecking)? = environment.updates

        #expect(updates == nil)
        #expect(environment.appState.lastError == nil)
    }

    // MARK: - Переключение активной модели (switchModel, Task 16, R9-R12, AC4-AC6)
    //
    // `AppEnvironment.engine`/`storage` не инжектируются напрямую (нет публичного шва) — вместо
    // этого `switchModel` принимает начальный движок и фабрику движка тем же приёмом, что и
    // `capture` выше (значение по умолчанию собирается ВНУТРИ инициализатора). Это даёт
    // детерминированную проверку отказа во время записи, порядка unload→prepare и сохранности
    // идентификатора при провале — без реальной загрузки CoreML-моделей с диска.

    /// Выполняет тело теста с гарантированным восстановлением `activeModelIdentifier` в
    /// `.standard` после — тем же приёмом, что `withRestoredInputDeviceUID` выше.
    private func withRestoredActiveModelIdentifier<T>(_ body: () async throws -> T) async rethrows -> T {
        let key = "activeModelIdentifier"
        let original = UserDefaults.standard.string(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        return try await body()
    }

    /// Выполняет тело теста с гарантированным восстановлением `preparedModelIdentifiers` в
    /// `.standard` после — тем же приёмом, что `withRestoredActiveModelIdentifier` выше.
    private func withRestoredPreparedModels<T>(_ body: () async throws -> T) async rethrows -> T {
        let key = "preparedModelIdentifiers"
        let original = UserDefaults.standard.stringArray(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        return try await body()
    }

    // MARK: - Сборка очереди файлов/ссылок и мягкое отсутствие (Task 28, R11, AC12)
    //
    // `fileTranscriptStore`/`transcriptionQueue`/наблюдатель за папкой собираются в `init` из
    // настоящих реализаций на диске (Application Support, `NSTemporaryDirectory()`) — путь не
    // инжектируется отдельно, тем же ограничением, что уже несёт `modelStore`/`history`
    // (doc-комментарий класса выше). Именно поэтому в тестовом прогоне они и не поднимаются:
    // очередь подметала бы общий каталог временных медиа и бралась обрабатывать сохранённые
    // задачи разработчика настоящим распознаванием (см. `AppEnvironment.isSyntheticRun`).
    //
    // Здесь проверяется то, что от `AppEnvironment` и требуется: конструктор не падает и не
    // виснет ни при одном мягком отсутствии, а живые подсистемы в тестах молчат. Сама сборка
    // очереди проверяется её собственным сьютом, которому отдают временный каталог.

    /// Выполняет тело теста с гарантированным восстановлением `watchedFolderPath` в `.standard`
    /// после — тем же приёмом, что `withRestoredInputDeviceUID` выше.
    private func withRestoredWatchedFolderPath<T>(_ body: () throws -> T) rethrows -> T {
        let key = "watchedFolderPath"
        let original = UserDefaults.standard.string(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        return try body()
    }

    @Test("переключение модели отказывает во время записи и не трогает сохранённый идентификатор")
    func switchModelIsRefusedWhileRecordingInProgress() async throws {
        await withRestoredActiveModelIdentifier {
            let appState = AppState()
            appState.recordingState = .recording
            let environment = AppEnvironment(appState: appState)
            var current = environment.preferences
            current.activeModelIdentifier = "previously-active-model"

            let outcome = await environment.switchModel(to: .senseVoiceSmallInt8)

            guard case .recordingInProgress(let reason) = outcome else {
                Issue.record("expected .recordingInProgress, got \(outcome)")
                return
            }
            #expect(!reason.isEmpty)
            #expect(environment.preferences.activeModelIdentifier == "previously-active-model")
        }
    }

    @Test("переключение модели выгружает прежний движок раньше, чем готовит новый")
    func switchModelUnloadsPreviousEngineBeforePreparingNext() async {
        let log = CallLog()
        let oldEngine = ModelSwitchSpyEngine(tag: "old", log: log)
        let newEngine = ModelSwitchSpyEngine(tag: "new", log: log)
        newEngine.prepareError = StubStorageFailure()

        let environment = AppEnvironment(
            appState: AppState(),
            engine: oldEngine,
            engineFactory: { _, _ in newEngine }
        )

        let outcome = await environment.switchModel(to: .senseVoiceSmallInt8)

        #expect(log.entries == ["old.unload", "new.prepare"], "unload прежнего обязан идти раньше prepare нового")
        guard case .prepareFailed = outcome else {
            Issue.record("expected .prepareFailed, got \(outcome)")
            return
        }
    }

    @Test("провал prepare() новой модели не трогает сохранённый идентификатор активной модели")
    func switchModelLeavesStoredIdentifierUntouchedWhenPrepareFails() async throws {
        await withRestoredActiveModelIdentifier {
            let log = CallLog()
            let environment = AppEnvironment(
                appState: AppState(),
                engine: ModelSwitchSpyEngine(tag: "old", log: log),
                engineFactory: { _, _ in
                    let engine = ModelSwitchSpyEngine(tag: "new", log: log)
                    engine.prepareError = StubStorageFailure()
                    return engine
                }
            )
            var current = environment.preferences
            current.activeModelIdentifier = "previously-active-model"

            let outcome = await environment.switchModel(to: .whisperSmall)

            guard case .prepareFailed = outcome else {
                Issue.record("expected .prepareFailed, got \(outcome)")
                return
            }
            #expect(environment.preferences.activeModelIdentifier == "previously-active-model")
        }
    }

    @Test("успешное переключение запоминает, что модель уже поднималась на этой машине")
    func successfulSwitchRemembersThePreparedModel() async throws {
        await withRestoredActiveModelIdentifier {
            await withRestoredPreparedModels {
                let log = CallLog()
                let environment = AppEnvironment(
                    appState: AppState(),
                    engine: ModelSwitchSpyEngine(tag: "old", log: log),
                    engineFactory: { _, _ in ModelSwitchSpyEngine(tag: "new", log: log) }
                )

                let outcome = await environment.switchModel(to: .senseVoiceSmallInt8)

                guard case .switched = outcome else {
                    Issue.record("expected .switched, got \(outcome)")
                    return
                }
                // От этой отметки зависит текст в разделе Models library: первая подготовка
                // модели занимает минуты компиляции CoreML, вторая — секунду, и пугать
                // многоминутным ожиданием дважды нельзя.
                #expect(environment.hasPreparedModel(.senseVoiceSmallInt8))
            }
        }
    }

    @Test("провал prepare() не отмечает модель подготовленной")
    func failedSwitchDoesNotRememberTheModel() async throws {
        await withRestoredActiveModelIdentifier {
            await withRestoredPreparedModels {
                let log = CallLog()
                let environment = AppEnvironment(
                    appState: AppState(),
                    engine: ModelSwitchSpyEngine(tag: "old", log: log),
                    engineFactory: { _, _ in
                        let engine = ModelSwitchSpyEngine(tag: "new", log: log)
                        engine.prepareError = StubStorageFailure()
                        return engine
                    }
                )

                _ = await environment.switchModel(to: .whisperSmall)

                #expect(environment.hasPreparedModel(.whisperSmall) == false)
            }
        }
    }

    @Test("приложение запускается независимо от того, установлена ли модель")
    func launchesRegardlessOfModelInstallation() {
        // `activateDictation()` уже сам мягко отказывается без модели (см. её doc-комментарий,
        // `guard (try? modelStore.verify(...)) != nil`) — здесь фиксируется соседний инвариант:
        // само построение `AppEnvironment` ни от модели, ни от `activateDictation()` не зависит,
        // не установленная модель тестовой машины (её ставит только живой онбординг) не рвёт `init`.
        _ = AppEnvironment(appState: AppState())
    }

    @Test("приложение запускается, когда наблюдаемая папка недоступна на диске")
    func launchesWithUnavailableWatchedFolder() {
        withRestoredWatchedFolderPath {
            let missingPath = NSTemporaryDirectory() + "kekoso-appenv-test-missing-\(UUID().uuidString)"
            UserDefaults.standard.set(missingPath, forKey: "watchedFolderPath")

            // Наблюдатель в тестовом прогоне не поднимается вовсе, но сохранённый путь всё
            // равно читается по дороге — `init` не должен ни бросить, ни повиснуть на пути,
            // ведущем в никуда.
            _ = AppEnvironment(appState: AppState())
        }
    }

    @Test("приложение запускается без настроенной папки-наблюдателя")
    func launchesWithoutWatchedFolder() {
        withRestoredWatchedFolderPath {
            UserDefaults.standard.removeObject(forKey: "watchedFolderPath")
            _ = AppEnvironment(appState: AppState())
        }
    }

    @Test("в тестовом прогоне живые подсистемы не поднимаются, и приложение это переживает")
    func liveSubsystemsStayDownDuringTests() {
        let environment = AppEnvironment(appState: AppState())

        // Правило одно на приложение: подсистема с расписанием, сетью или уборкой диска в
        // тестовом прогоне не заводится. Апдейтер молчит по нему с самого начала, очередь и
        // хранилище файловых стенограмм — с интеграции трёх фич: их `init` подметал общий
        // каталог временных медиа и брался обрабатывать сохранённые на диске задачи, то есть
        // тесты уходили в реальное распознавание и в сеть по данным разработчика.
        //
        // Проверяется не «выключено ради тишины», а ветка мягкого отсутствия: приложение
        // обязано собираться и жить без каждой из них.
        #expect(environment.transcriptionQueue == nil)
        #expect(environment.fileTranscriptStore == nil)
        #expect(environment.updates == nil)
        #expect(environment.appState.lastError == nil)
    }

    // MARK: - Предложение установить модель в разделе Transcribe (AC12)

    @Test("без установленной модели показывается предложение установить её (AC12)")
    func transcribeSuggestsInstallingModelWhenMissing() {
        #expect(TranscribeViewLogic.isTranscriptionModelInstalled([]) == false)
    }

    @Test("с установленной моделью предложение не нужно")
    func transcribeDoesNotSuggestInstallingModelWhenPresent() {
        #expect(TranscribeViewLogic.isTranscriptionModelInstalled([.parakeetTDTv3Int8]) == true)
    }

    @Test("любая установленная модель годится — очередь больше не требует именно Parakeet")
    func transcribeAcceptsAnyInstalledModel() {
        // Раньше здесь была бы «модель не установлена»: очередь умела только Parakeet, и
        // человек с одним Whisper читал требование поставить вторую модель без всякой нужды.
        #expect(TranscribeViewLogic.isTranscriptionModelInstalled([.whisperSmall]) == true)
        #expect(TranscribeViewLogic.isTranscriptionModelInstalled([.senseVoiceSmallInt8]) == true)
    }
}

/// Шпион `ASREngine` для проверки порядка операций `switchModel` (Task 16) — журналирует
/// `unload`/`prepare` в общий `CallLog` под именем `tag`, без реальной загрузки CoreML.
nonisolated final class ModelSwitchSpyEngine: ASREngine, @unchecked Sendable {
    private let tag: String
    private let log: CallLog
    var isReady = true
    var prepareError: Error?

    init(tag: String, log: CallLog) {
        self.tag = tag
        self.log = log
    }

    func prepare() async throws {
        log.record("\(tag).prepare")
        if let prepareError {
            throw prepareError
        }
    }

    func transcribe(_ samples: [Float], language: ASRLanguage?) async throws -> Transcript {
        Transcript(text: "")
    }

    func unload() async {
        log.record("\(tag).unload")
    }
}
