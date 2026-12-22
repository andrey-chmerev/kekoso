//
//  MicrophoneCaptureTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты чистой логики захвата звука (`AudioCaptureLogic`) — даунмикс, валидация формата,
/// детектор цифровых нулей, вычисление уровня. Живой `AVAudioEngine` и микрофон здесь не
/// участвуют — юнит-тест железо не заменяет, реальный захват проверяется вручную
/// (см. plan.md, задача 12, пункт Manual).
@Suite("Захват звука (MicrophoneCapture / AudioCaptureLogic)")
struct MicrophoneCaptureTests {
    // MARK: - Даунмикс в моно

    @Test("даунмикс усредняет два канала синтетического стерео-буфера")
    func downmixAveragesStereoBuffer() {
        let left: [Float] = [1.0, 0.5, -1.0, 0.0]
        let right: [Float] = [-1.0, 0.5, 1.0, 0.0]

        let mono = AudioCaptureLogic.downmixToMono(channels: [left, right])

        #expect(mono == [0.0, 0.5, 0.0, 0.0])
    }

    @Test("даунмикс усредняет четыре канала многоканального интерфейса без ухода в тишину")
    func downmixAveragesFourChannelBuffer() {
        let channels: [[Float]] = [
            [1.0, 1.0],
            [1.0, 1.0],
            [1.0, 1.0],
            [1.0, 1.0]
        ]

        let mono = AudioCaptureLogic.downmixToMono(channels: channels)

        // Все каналы одинаковы и не нулевые — на конвертере, который берёт только левый
        // канал, результат совпал бы случайно; здесь важно, что при разных каналах не
        // получилась бы тишина. Проверяем на несимметричном наборе отдельным тестом ниже.
        #expect(mono == [1.0, 1.0])
    }

    @Test("даунмикс не даёт тишину, когда «левый» канал в отличие от остальных нулевой")
    func downmixDoesNotCollapseToSilenceWhenFirstChannelIsZero() {
        // Симулирует ситуацию с Pitfall 10: AVAudioConverter взял бы только левый канал
        // (нулевой) и выдал бы тишину. Ручной даунмикс обязан учесть остальные каналы.
        let channels: [[Float]] = [
            [0.0, 0.0],
            [1.0, 1.0],
            [1.0, 1.0],
            [1.0, 1.0]
        ]

        let mono = AudioCaptureLogic.downmixToMono(channels: channels)

        #expect(mono.allSatisfy { $0 != 0 })
    }

    @Test("даунмикс пустого набора каналов отдаёт пустой массив")
    func downmixOfEmptyChannelsIsEmpty() {
        #expect(AudioCaptureLogic.downmixToMono(channels: []).isEmpty)
    }

    // MARK: - Валидация формата

    @Test("валидация формата не бросает ошибку на разумных значениях")
    func validateInputFormatSucceedsForReasonableFormat() throws {
        try AudioCaptureLogic.validateInputFormat(sampleRate: 48000, channelCount: 2)
    }

    @Test("валидация формата бросает ошибку при нулевой частоте дискретизации")
    func validateInputFormatThrowsOnZeroSampleRate() {
        #expect(throws: AudioCaptureError.self) {
            try AudioCaptureLogic.validateInputFormat(sampleRate: 0, channelCount: 2)
        }
    }

    @Test("валидация формата бросает ошибку при нуле каналов")
    func validateInputFormatThrowsOnZeroChannelCount() {
        #expect(throws: AudioCaptureError.self) {
            try AudioCaptureLogic.validateInputFormat(sampleRate: 48000, channelCount: 0)
        }
    }

    @Test("ошибка невалидного формата несёт исходные значения, а не просто факт сбоя")
    func invalidInputFormatErrorCarriesOriginalValues() {
        do {
            try AudioCaptureLogic.validateInputFormat(sampleRate: 0, channelCount: 0)
            Issue.record("ожидалась ошибка invalidInputFormat")
        } catch let error as AudioCaptureError {
            #expect(error == .invalidInputFormat(sampleRate: 0, channelCount: 0))
        } catch {
            Issue.record("неожиданный тип ошибки: \(error)")
        }
    }

    // MARK: - Детектор цифровых нулей

    @Test("детектор не считает поток цифровых нулей живым сигналом")
    func zeroStreamIsNotLiveSignal() {
        let silentDeviceBuffer = [Float](repeating: 0, count: 4096)

        #expect(AudioCaptureLogic.containsLiveSignal(silentDeviceBuffer) == false)
    }

    @Test("детектор считает буфер живым при одном ненулевом сэмпле среди нулей")
    func bufferWithSingleNonZeroSampleIsLive() {
        var buffer = [Float](repeating: 0, count: 4096)
        buffer[2048] = 0.001

        #expect(AudioCaptureLogic.containsLiveSignal(buffer) == true)
    }

    @Test("детектор не путает тихую, но живую волну с потоком нулей")
    func quietButLiveWaveIsNotConfusedWithZeroStream() {
        // Пользователь молчит, но железо всё равно отдаёт низкоуровневый шум — не нули.
        let quietNoise: [Float] = [0.0002, -0.0001, 0.0001, -0.0002]

        #expect(AudioCaptureLogic.containsLiveSignal(quietNoise) == true)
    }

    // MARK: - Уровень сигнала

    @Test("пиковый уровень буфера — максимум модуля сэмпла")
    func peakLevelIsMaxAbsoluteSample() {
        let buffer: [Float] = [0.1, -0.8, 0.3, -0.2]

        #expect(AudioCaptureLogic.peakLevel(buffer) == 0.8)
    }

    @Test("пиковый уровень пустого буфера равен нулю")
    func peakLevelOfEmptyBufferIsZero() {
        #expect(AudioCaptureLogic.peakLevel([]) == 0)
    }

    // MARK: - Выбор устройства ввода

    /// Набор устройств «как на реальной машине»: встроенный микрофон по умолчанию и
    /// подключённые AirPods.
    private var devices: [AudioInputDevice] {
        [
            AudioInputDevice(id: 51, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isDefault: true),
            AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false)
        ]
    }

    @Test("системным устройством считается помеченное как default")
    func systemDefaultIsPicked() {
        let selection = AudioDeviceLogic.systemDefault(among: devices)

        #expect(selection?.uid == "BuiltInMicrophoneDevice")
    }

    @Test("без устройства по умолчанию берётся первое доступное, а не ничего")
    func firstDeviceIsUsedWhenNoDefaultMarked() {
        let withoutDefault = [
            AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false)
        ]

        #expect(AudioDeviceLogic.systemDefault(among: withoutDefault)?.id == 74, "пустое место читается как поломка")
    }

    @Test("при пустом списке устройств показывать нечего")
    func emptyDeviceListYieldsNoSelection() {
        #expect(AudioDeviceLogic.systemDefault(among: []) == nil)
    }

    // MARK: - Пересоздание движка после смены устройства

    @Test("попытки поднять движок ограничены и не уходят в бесконечный цикл")
    func restartAttemptsAreBounded() {
        #expect(AudioDeviceLogic.shouldRetry(attemptsSoFar: 0))
        #expect(AudioDeviceLogic.shouldRetry(attemptsSoFar: AudioDeviceLogic.maxRestartAttempts - 1))
        #expect(!AudioDeviceLogic.shouldRetry(attemptsSoFar: AudioDeviceLogic.maxRestartAttempts))
        #expect(!AudioDeviceLogic.shouldRetry(attemptsSoFar: AudioDeviceLogic.maxRestartAttempts + 1))
    }

    @Test("между попытками есть пауза — новому устройству нужно время встать в строй")
    func restartHasADelay() {
        #expect(AudioDeviceLogic.restartDelay > 0)
    }

    @Test("исчерпание попыток даёт исход с сообщением, а не молчаливую остановку")
    func exhaustedRestartsProduceAnExplainedFailure() {
        let outcome = AudioDeviceLogic.exhaustedOutcome()

        guard case .failed(let reason) = outcome else {
            Issue.record("исход обязан быть failed, а не тишиной")
            return
        }
        #expect(!reason.isEmpty)
        #expect(reason.contains("kept"), "пользователь должен узнать, что сказанное не потеряно")
    }

    @Test("успешное продолжение записи несёт имя нового устройства")
    func resumedOutcomeCarriesDeviceName() {
        let outcome = DeviceChangeOutcome.resumed(deviceName: "AirPods Pro")

        #expect(outcome == .resumed(deviceName: "AirPods Pro"))
        #expect(outcome != AudioDeviceLogic.exhaustedOutcome())
    }

    // MARK: - Подмена устройства (AudioCaptureLogic.isSubstituted, REV-2, AC4)

    @Test("явный выбор, применённый как есть, подменой не считается")
    func explicitSelectionAppliedAsIsIsNotSubstitution() {
        #expect(!AudioCaptureLogic.isSubstituted(requestedUID: "AirPods-Pro-1A2B", appliedUID: "AirPods-Pro-1A2B"))
    }

    @Test("явно выбранное недоступное устройство, замещённое другим, — подмена")
    func explicitSelectionResolvedToADifferentDeviceIsSubstitution() {
        #expect(AudioCaptureLogic.isSubstituted(
            requestedUID: "AirPods-Pro-1A2B",
            appliedUID: "BuiltInMicrophoneDevice"
        ))
    }

    @Test("отсутствие явного выбора (системное умолчание) никогда не подмена")
    func noExplicitSelectionIsNeverSubstitution() {
        #expect(!AudioCaptureLogic.isSubstituted(requestedUID: nil, appliedUID: "BuiltInMicrophoneDevice"))
        #expect(!AudioCaptureLogic.isSubstituted(requestedUID: nil, appliedUID: nil))
    }

    @Test("явный выбор без какого-либо применённого устройства — тоже подмена")
    func explicitSelectionWithNoAppliedDeviceIsSubstitution() {
        #expect(AudioCaptureLogic.isSubstituted(requestedUID: "AirPods-Pro-1A2B", appliedUID: nil))
    }

    // MARK: - Бэкенд захвата (MicrophoneCapture / AVCaptureSession)
    //
    // Живой захват (реальные буферы, реальное устройство, разрешение TCC) юнит-тестом не
    // заменяется и проверяется вручную — см. `plan.md`, задача 12, пункт Manual. Ниже — то,
    // что проверяется без железа: поведение `AVCaptureSession` вокруг стартов/остановок.

    @Test("cancel() без предварительного start() не падает и не оставляет сессию запущенной")
    @MainActor
    func cancelWithoutStartDoesNotCrash() async {
        let capture = MicrophoneCapture()

        capture.cancel()

        // `cancel()` уводит `stopRunning()` на `sessionQueue` асинхронно (fire-and-forget) —
        // короткая пауза даёт очереди время отработать перед тем, как тест завершится.
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    @Test("stop() без предварительного start() отдаёт пустой массив и не падает")
    @MainActor
    func stopWithoutStartReturnsEmptyArray() async {
        let capture = MicrophoneCapture()

        let samples = await capture.stop()

        #expect(samples.isEmpty)
    }

    @Test("повторный вход в start() во время старта отдаёт alreadyStarting")
    @MainActor
    func concurrentStartThrowsAlreadyStarting() async {
        let capture = MicrophoneCapture()

        // Первый вызов уходит в состояние "старт идёт" уже на своей синхронной части, до
        // `await` на `sessionQueue`. Короткая пауза даёт ему время дойти ровно до этой точки,
        // прежде чем второй вызов застанет флаг выставленным (Pitfall из шапки файла: два
        // перекрывающихся `start()` не должны оба пройти).
        let firstTask = Task { try? await capture.start() }
        try? await Task.sleep(nanoseconds: 5_000_000)

        do {
            _ = try await capture.start()
            Issue.record("второй параллельный start() обязан бросить alreadyStarting")
        } catch let error as AudioCaptureError {
            #expect(error == .alreadyStarting)
        } catch {
            Issue.record("неожиданный тип ошибки: \(error)")
        }

        _ = await firstTask.value
        _ = await capture.stop()
    }

    // Что микрофон действительно не остаётся горячим после `cancel()` (R7, AC8), юнит-тестом
    // не проверяется, и попытка была ошибкой: тест стартовал живой захват, спал 100 мс и ждал,
    // что сэмплов не придёт, — на машине с выданным разрешением они приходят, и тест флакует.
    // Свойство «индикатор записи погас, `kAudioDevicePropertyDeviceIsRunningSomewhere` = false»
    // проверяется на живом железе (plan.md, задача 14, пункт 9).

    // MARK: - Отмена, привязанная к сессии (MicrophoneCapture.cancel(session:), REV-3)
    //
    // Захват один на приложение — экран онбординга и конвейер диктовки делят один и тот же
    // экземпляр. `cancel(session:)` обязан отменять запись, только если переданная сессия и
    // есть та, что активна прямо сейчас: иначе экран, который сам ничего не начинал, мог бы
    // оборвать чужую запись просто открывшись поверх неё.
    //
    // Положительные ветки этого правила (своя сессия отменяет, чужая — не трогает) требуют
    // реально идущей записи: `activeSessionID` выставляется единственным способом — успешным
    // `start()`, то есть живым `AVCaptureSession` на живом устройстве. Тесты, которые ради
    // этого поднимали настоящий микрофон, были зелёными ровно на машине разработчика, где
    // выдано разрешение TCC и есть физический вход; на чистом чекауте `start()` детерминированно
    // бросает `sessionFailedToStart`, и красный прогон не имел бы отношения к изменению кода
    // (REV-24 — тот же класс ошибки, что и удалённый тест на AC8 выше). Они перенесены в
    // приёмку на живом железе: `docs/specs/microphone-selection/field-checks.md`, раздел
    // «Из ревью (REV-24)».
    //
    // Здесь остаётся ветка, которую видно без железа: активной записи нет, `activeSessionID`
    // равен `nil` — и тогда никакая сессия, ни чужая, ни своя уже отменённая, не должна ни
    // уронить процесс, ни оставить захват в состоянии «пишу». Это ровно то, чем по факту было
    // «повторная отмена той же сессии безвредна»: после первой отмены `activeSessionID` уже
    // `nil`, и вторая идёт по этому самому пути.

    @Test("cancel(session:) без активной записи безвреден — и для чужой сессии, и для повторной")
    @MainActor
    func cancelWithSessionIsHarmlessWhenNothingIsRecording() async {
        let capture = MicrophoneCapture()
        let session = AudioSession(
            id: UUID(),
            startedAt: Date(),
            appliedDevice: nil,
            deviceWasSubstituted: false
        )
        let anotherSession = AudioSession(
            id: UUID(),
            startedAt: Date(),
            appliedDevice: nil,
            deviceWasSubstituted: false
        )

        capture.cancel(session: session)
        capture.cancel(session: session)
        capture.cancel(session: anotherSession)

        #expect(!capture.isCapturing, "отмена без записи не должна выдумать активный захват")

        // `cancel()` уводит `stopRunning()` на `sessionQueue` асинхронно (fire-and-forget) —
        // пауза даёт очереди отработать до конца теста, как в `cancelWithoutStartDoesNotCrash`.
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    // MARK: - Порядок «остановка сессии → сброс буфера» (REV-4)
    //
    // Раньше `cancel()` выбрасывал накопленные сэмплы синхронно на `MainActor`, ДО того как
    // `stopRunning()` (поставленный на `sessionQueue` асинхронно) фактически останавливал
    // сессию — окно в десятки миллисекунд, в которое делегат успевал дописать хвостовые
    // сэмплы отменённой записи в буфер уже следующей. Фикс переносит и выброс сэмплов
    // (`cancel()`), и их сброс (`start()`) на тот же `sessionQueue`, серийность которого и
    // даёт порядок. Автотеста здесь нет намеренно: смысл проверки — в том, что делегат
    // ФАКТИЧЕСКИ работающей сессии не дописывает хвост отменённой записи в буфер следующей, а
    // без живой сессии делегата не существует и проверять нечего. Стресс-прогон «cancel() →
    // start() → cancel() пять раз подряд» поднимал настоящий микрофон на каждой итерации и был
    // зелёным только на машине с выданным разрешением (REV-24) — перенесён в приёмку на живом
    // железе: `docs/specs/microphone-selection/field-checks.md`, раздел «Из ревью (REV-24)».

    // MARK: - Маршрутизация входа (MicrophoneCapture / InputSelectionLogic)
    //
    // Реальные UID устройств и живой `AVCaptureSession` здесь не участвуют — резолв конкретного
    // железа проверяется вручную. Ниже — то, что проверяется без него: чистый дебaунс
    // (`InputSelectionLogic`) и то, что `selectInputDevice` не подменяет сохранённый выбор на
    // `nil`, когда устройство временно недоступно (R9, AC4).

    @Test("окно дебаунса схлопывает запрос, пришедший сразу вслед за предыдущим")
    func selectionDebounceCoalescesRapidRequest() {
        #expect(InputSelectionLogic.shouldCoalesce(elapsedSincePrevious: 0))
        #expect(InputSelectionLogic.shouldCoalesce(elapsedSincePrevious: 0.01))
        #expect(InputSelectionLogic.shouldCoalesce(
            elapsedSincePrevious: InputSelectionLogic.debounceInterval - 0.01
        ))
    }

    @Test("запрос, пришедший после окна дебаунса, не схлопывается")
    func selectionDebounceDoesNotCoalesceAfterWindow() {
        #expect(!InputSelectionLogic.shouldCoalesce(elapsedSincePrevious: InputSelectionLogic.debounceInterval))
        #expect(!InputSelectionLogic.shouldCoalesce(elapsedSincePrevious: InputSelectionLogic.debounceInterval + 1))
        #expect(
            !InputSelectionLogic.shouldCoalesce(elapsedSincePrevious: .infinity),
            "первый запрос серии — не с чем схлопывать"
        )
    }

    @Test("отрицательный интервал (защита от переполнения времени) не считается совпадением")
    func selectionDebounceRejectsNegativeElapsed() {
        #expect(!InputSelectionLogic.shouldCoalesce(elapsedSincePrevious: -0.01))
    }

    /// UID, которого заведомо нет ни в одной системе — им проверяется деградация выбора.
    private static let phantomDeviceUID = "definitely-not-a-real-device-uid"

    @Test("selectInputDevice сохраняет выбор, даже если устройство сейчас недоступно (R9, AC4)")
    @MainActor
    func selectInputDevicePreservesUIDWhenDeviceIsCurrentlyUnavailable() {
        // `selectInputDevice` живую сессию не поднимает (микрофон не открывается), но читает
        // текущий список входов из HAL — а он у каждой машины свой. Раньше тест молча
        // предполагал, что вход есть хотя бы один, и на машине без входных устройств краснел
        // по причине, к коду отношения не имеющей (REV-24). Поэтому проверяется не «выбор
        // сохранился», а инвариант, связывающий исход со списком: отказ допустим ровно тогда,
        // когда резолвить не во что вообще. Обе ветки — настоящие проверки, ни одна не скип.
        let capture = MicrophoneCapture()
        let available = AudioDeviceRegistry.inputDevices()

        do {
            try capture.selectInputDevice(uid: Self.phantomDeviceUID)

            // Резолв удался — значит, деградация на системное умолчание сработала (R9, AC4),
            // и сохранённый выбор не имел права подмениться на `nil`: устройство может
            // появиться позже, и тогда запись должна вернуться на него.
            #expect(capture.selectedDeviceUID == Self.phantomDeviceUID)
            #expect(!available.isEmpty, "резолв не может удаться при пустом списке входов")
        } catch let error as AudioCaptureError {
            // Единственный законный отказ — вырожденный случай «входов в системе нет вовсе».
            #expect(error == .deviceSelectionFailed(uid: Self.phantomDeviceUID))
            #expect(available.isEmpty, "отказ допустим, только когда резолвить не во что")
            #expect(capture.selectedDeviceUID == nil, "неприменённый выбор не должен сохраниться")
        } catch {
            Issue.record("неожиданный тип ошибки: \(error)")
        }
    }

    @Test("selectInputDevice(nil) возвращает выбор к системному умолчанию")
    @MainActor
    func selectInputDeviceNilResetsSelectionToSystemDefault() throws {
        let capture = MicrophoneCapture()
        // Предусловие зависит от наличия входов в системе (см. тест выше), поэтому его успех
        // проверяется явно, а не предполагается: на машине без входов проверка сброса просто
        // стартует с уже пустого выбора, и тогда важно, что сброс её не сломал.
        let selectionApplied = (try? capture.selectInputDevice(uid: Self.phantomDeviceUID)) != nil
        #expect(capture.selectedDeviceUID == (selectionApplied ? Self.phantomDeviceUID : nil))

        try capture.selectInputDevice(uid: nil)

        #expect(capture.selectedDeviceUID == nil, "nil обязан сбрасывать выбор, а не сохранять прежний")
    }

    @Test("deviceListChanges публикует снимок списка при смене выбора")
    @MainActor
    func deviceListChangesEmitsOnSelection() async throws {
        let capture = MicrophoneCapture()
        var iterator = capture.deviceListChanges.makeAsyncIterator()

        try capture.selectInputDevice(uid: nil)

        let emission = await iterator.next()
        #expect(emission != nil)
    }

    @Test("deviceListChanges публикует снимок списка сам по себе, без явного выбора (R8, AC14)")
    @MainActor
    func deviceListChangesEmitsFromLiveWatcherWithoutSelection() async throws {
        // `AudioDeviceWatcher` эмитит текущий снимок списка сразу при создании (см. его
        // `init()`/`emitSnapshot()`) — `MicrophoneCapture` подписан на `updates` с собственного
        // `init()`, так что первое значение приходит без единого вызова `selectInputDevice`.
        // Живое подключение/отключение железа здесь не воспроизводится, но сам факт подписки —
        // да, и это ровно то, что раньше было заготовкой без реализации.
        let capture = MicrophoneCapture()
        var iterator = capture.deviceListChanges.makeAsyncIterator()

        let emission = await iterator.next()
        #expect(emission != nil)
    }

}

// Восстановление сессии после отвала входа (R11, AC6) — `SessionRecoveryLogic` и
// `SessionRecoveryCoordinator` — покрыто отдельным файлом `SessionRecoveryCoordinatorTests.swift`,
// чтобы не раздувать этот сверх порога `swiftlint`.
