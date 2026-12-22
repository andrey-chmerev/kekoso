//
//  AppEnvironment+CallRecording.swift
//  Kekoso
//

import Foundation
import os

/// Сборка конвейера записи созвонов — единственное место, где встречаются его реализации.
///
/// Отдельным файлом, а не строками в `AppEnvironment.swift`: тот уже собирает весь граф
/// приложения и упирается в предел длины, который держит swiftlint. Дробление по темам — тот же
/// приём, что `AppEnvironment+MCP` и `AppEnvironment+Vocabulary`.
extension AppEnvironment {
    /// Поднимает запись созвонов, если для неё есть всё необходимое.
    ///
    /// Всё, что может отсутствовать, отсутствует мягко: без хранилища записей или без очереди
    /// распознавания приложение обязано запускаться — просто раздел объяснит, что запись
    /// недоступна. Разрешение на запись системного звука здесь не проверяется, потому что
    /// проверить его нечем (research.md `call-recording`, Pitfall 3): отказ выяснится по тишине
    /// уже во время первой записи.
    func assembleCallRecording() {
        guard let transcriptionQueue else {
            logger.error("call recording not assembled: transcription queue is unavailable")
            return
        }
        // Хранилище собрано в `init` (см. `AppEnvironment.recordingStore`) — здесь оно только
        // берётся: второй экземпляр поверх той же папки означал бы два независимых читателя
        // одних и тех же записей, а один из них (MCP-чтение) собирается раньше этого вызова.
        guard let store = recordingStore else {
            logger.error("call recording not assembled: Application Support is unavailable")
            return
        }

        let recorder = ProcessTapRecorder()
        // Микрофон берётся тот же, что человек выбрал для диктовки: заводить второй выбор в
        // настройках значило бы спрашивать об одном и том же дважды.
        recorder.microphoneDeviceUID = preferences.inputDeviceUID

        let coordinator = CallRecordingCoordinator(
            capture: recorder,
            store: store,
            queue: transcriptionQueue,
            // Та же плавающая панель, что у диктовки: второй такой поверх чужих окон быть не
            // должно. Показывается она только на старте — «подключаюсь», пока Core Audio
            // поднимает устройство, и пара секунд записи, чтобы человек увидел живую волну.
            panel: panel,
            indicator: callRecordingMascot,
            // Диктовка панель не уступает: она вставляет текст под курсор здесь и сейчас, а
            // созвон пишется в файл и подождёт.
            isDictating: { [weak appState] in appState?.recordingState != .idle },
            // Эхоподавитель включён всегда и сам решает, нужен ли он: если человек в наушниках,
            // корреляции между дорожками нет, и дорожка остаётся нетронутой. Настройки для этого
            // не заводится — вопрос «есть ли эхо» решается по самой записи точнее, чем человеком
            // по памяти о том, в чём он был на прошлом созвоне.
            echoCanceller: AcousticEchoCanceller(),
            // `AppPreferences` — значимый тип поверх `UserDefaults`: свежий экземпляр читает и
            // пишет тот же общий `defaults`, что и остальные. Тот же приём, что в
            // `AppEnvironment+MCP` — иначе запись пришлось бы делать через `var` в графе.
            hasShownConsentReminder: { AppPreferences().callRecordingConsentShown },
            markConsentReminderShown: {
                var preferences = AppPreferences()
                preferences.callRecordingConsentShown = true
            }
        )

        callRecording = coordinator

        // Пока идёт запись созвона, приложение молчит: тап больше не исключает собственный
        // процесс (иначе его нечем разбудить, см. `OutputKeepAlive`), и сигналы диктовки иначе
        // попали бы в запись.
        sounds.isCallRecording = { [weak coordinator] in coordinator?.isRecording == true }

        // Хоткей записи созвона ведёт прямо в координатор, минуя конвейер диктовки: два
        // независимых конвейера, и посредник между ними означал бы, что один способен помешать
        // другому (R13, AC11).
        hotkey.onCallRecordingToggle = { [weak coordinator] in
            Task { @MainActor in coordinator?.toggle() }
        }
    }
}

extension AppEnvironment {
    static func makeSpeakerDetection(store: FileTranscriptStoring, defaults: UserDefaults) -> SpeakerDetection {
        let directory = store.fileURL.deletingLastPathComponent().appendingPathComponent("SpeakerModels")
        let file = store.fileURL.deletingLastPathComponent().appendingPathComponent("Voices/profiles.json")
        return SpeakerDetection(analyzer: FluidSpeakerAnalyzer(directory: directory), defaults: defaults,
                                voices: VoiceLibrary(file: file))
    }
}
