//
//  DictationLogic.swift
//  Kekoso
//

import Foundation

/// Чистые решения конвейера: пороги и тексты, которые увидит пользователь.
/// Вынесены отдельно, потому что именно они определяют, узнает ли человек, что случилось
/// с его словами, — а проверять это на живом конвейере пришлось бы голосом.
///
/// Вынесен из `DictationCoordinator.swift` в отдельный файл (Task 27): тот файл стоял в
/// 498 строках из 500 допустимых (`file_length`), и добавить решение о поведении хоткея во
/// время обработки очереди туда было уже физически некуда — перенос чистый, без изменений
/// в самом наборе решений, кроме новых ниже.
nonisolated enum DictationLogic {
    /// Минимальная длительность реплики. Ниже неё движок отвечает системной ошибкой
    /// `invalidAudioData`, которую пользователю показывать нельзя: он нажал слишком коротко,
    /// а не сломал приложение.
    static let minimumSpeechDuration: TimeInterval = 0.3

    /// Слишком ли короткая реплика, чтобы отдавать её движку.
    static func isTooShort(sampleCount: Int, sampleRate: Double = AudioCaptureLogic.targetSampleRate) -> Bool {
        guard sampleRate > 0 else { return true }
        return Double(sampleCount) / sampleRate < minimumSpeechDuration
    }

    /// Длительность реплики по числу семплов — то, что уходит в историю и даёт WPM.
    /// `nil` при негодной частоте: лучше «скорость неизвестна», чем деление на ноль.
    static func duration(sampleCount: Int, sampleRate: Double = AudioCaptureLogic.targetSampleRate) -> TimeInterval? {
        guard sampleRate > 0, sampleCount > 0 else { return nil }
        return Double(sampleCount) / sampleRate
    }

    /// Подсказка при слишком коротком нажатии.
    static var tooShortMessage: String {
        Localized.text("That was too short to transcribe — hold the shortcut while you speak.")
    }

    /// Уведомление о подмене устройства (REV-2, AC4): запрошенное недоступно прямо сейчас
    /// (AirPods в кейсе), запись пошла на системном умолчании. Короткое и по факту — какое
    /// устройство слушаем вместо выбранного, — а не алерт: сама запись при этом не прерывается.
    static func deviceSubstitutionNotice(appliedDeviceName: String?) -> String {
        let name = appliedDeviceName ?? Localized.text("the system default microphone")
        return Localized.text("Your selected microphone isn’t available — recording on \(name) instead.")
    }

    /// Сообщение об исходе доставки. `nil`, если объяснять нечего.
    ///
    /// Каждая ветка называет, где текст лежит: он записан в историю **до** попытки вставки,
    /// и это единственная причина, по которой слова не теряются.
    static func failureMessage(for failure: DeliveryFailure) -> String {
        switch failure {
        case .noFocusedTextField:
            return Localized.text("There was no text field to paste into. Your text is saved in History.")
        case .postEventAccessDenied:
            return Localized.text("""
                Kekoso is not allowed to send keystrokes, so it could not paste. \
                Your text is saved in History.
                """)
        case .pasteNotAcknowledged:
            return Localized.text("The app did not accept the paste. Your text is saved in History.")
        case .secureInputActive(let blamedProcess):
            let culprit = blamedProcess.map { Localized.text(" “\($0)” is holding it.") } ?? ""
            return Localized.text(
                "Secure Input is on, so Kekoso could not paste.\(culprit) Your text is saved in History."
            )
        }
    }

    /// Переводит исход доставки в запись истории.
    static func historyOutcome(from outcome: DeliveryOutcome) -> TranscriptDeliveryOutcome {
        switch outcome {
        case .pasted:
            return .delivered
        case .notDelivered(let reason):
            return .notDelivered(reason: failureMessage(for: reason))
        }
    }

    // MARK: - Диктовка и очередь файлов (Task 27, R10, R32, AC10)

    /// Как очередь файлов должна отреагировать на смену `RecordingState` — вызывается из
    /// `TranscriptionQueue` при каждой смене состояния диктовки, не из `DictationCoordinator`
    /// (у очереди нет причин знать про диктовку иначе, чем через уже существующий `AppState`).
    ///
    /// Диктовка и очередь делят один Neural Engine (research.md Pitfall 26) — параллельно они
    /// не работают. Питфол называет три варианта: приоритет диктовке с паузой очереди, отдельный
    /// экземпляр менеджера модели, ожидание. Выбрана пауза:
    /// - **не ожидание** — Done задачи прямо запрещает диктовке ждать конца двухчасового файла;
    ///   после `.recording`/`.processing` активная задача очереди останавливается сразу, а не
    ///   доезжает до своей естественной точки остановки;
    /// - **не отдельный экземпляр движка** — `FluidAudioFileTranscriber` и так не переиспользует
    ///   `AsrManager` `FluidAudioASREngine` (см. её doc-комментарий), но это развязка параллельной
    ///   разработки, а не решение конкуренции за физическое железо: два живых экземпляра
    ///   одновременно всё равно борются за один Neural Engine, и гонка (а с ней — непредсказуемая
    ///   скорость и температура) никуда не девается. Пауза убирает её полностью, а не переносит
    ///   на аппаратный уровень.
    ///
    /// Правило одно на любое состояние очереди (Done — «одинаково при любом её состоянии»):
    /// решение приходит извне (от `RecordingState`), а не от того, пуста очередь, ждёт или
    /// активна, — очередь не заводит для диктовки отдельную ветку на каждую свою фазу.
    /// `.pauseActiveJob` на пустой или только ждущей очереди — не особый случай, а тот же самый
    /// приказ, которому просто нечего отменять (`Task?.cancel()` на `nil` — no-op).
    ///
    /// Остановленная задача не теряется: она возвращается в `.waiting`, а не в `.cancelled`
    /// (её не отменял пользователь), и `.resume` подхватывает её заново, когда диктовка
    /// закончится. Цена — для задачи на середине распознавания повтор с нуля (у `AsrManager`
    /// нет промежуточного чекпойнта), но диктовка занимает секунды, а не часы файла в очереди,
    /// так что накладные расходы паузы пренебрежимо малы рядом с длиной самой задачи —
    /// и несравнимо дешевле, чем непредсказуемая или ждущая диктовка.
    static func queueAction(for recordingState: RecordingState) -> QueueDictationAction {
        switch recordingState {
        case .recording, .processing:
            return .pauseActiveJob
        case .idle:
            return .resume
        }
    }

    /// Действие, которое `TranscriptionQueue` производит в ответ на `queueAction(for:)`.
    enum QueueDictationAction: Equatable {
        /// Останавливает исполняемую сейчас задачу очереди, если она есть, и возвращает её
        /// в `.waiting`.
        case pauseActiveJob

        /// Диктовка закончилась (включая отмену и любой отказ гейта) — очередь может брать
        /// в работу следующую `.waiting`-задачу.
        case resume
    }
}
