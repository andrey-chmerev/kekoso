//
//  MicrophoneCapture+Session.swift
//  Kekoso
//

import AVFoundation
import Foundation
import os

/// Всё, что исполняется на `sessionQueue`: запуск и остановка `AVCaptureSession`, сборка её
/// графа и восстановление после `AVCaptureSessionRuntimeError`. Вынесено из
/// `MicrophoneCapture.swift` отдельным файлом — в основном остаётся протокольная поверхность
/// захвата (старт, стоп, выбор устройства), здесь живёт кухня самой сессии.
extension MicrophoneCapture {
    // MARK: - Запуск и остановка сессии (исполняется на `sessionQueue`)

    /// Единственная точка запуска сессии в классе: приём буферов включается ровно вместе с
    /// `startRunning()`. Развести их — значит завести отказ, который выглядит как молчащий
    /// человек: сессия работает, буферы идут, а состояние их не принимает.
    nonisolated func startRunningAcceptingBuffers() {
        state.resumeDelivery()
        session.startRunning()
    }

    /// Единственная точка остановки: сессия останавливается, приём буферов гасится, и очередь
    /// доставки дожидается делегатских вызовов, уже начавших работу (REV-26).
    ///
    /// `audioQueue.sync` и есть барьер: очередь сериальная, поэтому пустой блок на ней
    /// исполняется строго после всех ранее поставленных — когда он вернулся, ни одного буфера
    /// остановленной сессии в полёте не осталось, и следующий `start()` не рискует получить
    /// хвост предыдущей записи в голову своей. Гасить приём ДО `stopRunning()` было бы дороже
    /// правильного: `stopRunning()` блокирует на 45–90 мс, и всё сказанное за это время
    /// человеком было бы выброшено. Дедлока здесь нет — делегат на `sessionQueue` не ходит,
    /// наружу он отдаёт только асинхронные `Task { @MainActor }`.
    nonisolated func stopRunningAndDrainDelivery() {
        if session.isRunning {
            session.stopRunning()
        }
        state.suspendDelivery()
        audioQueue.sync {}
    }

    // MARK: - Конфигурация сессии (исполняется на `sessionQueue`)

    /// Гарантирует, что выход настроен, а вход соответствует желаемому UID.
    nonisolated func configureSessionIfNeeded(desiredUID: String?) {
        ensureOutputConfigured()
        ensureInputMatchesSelection(desiredUID: desiredUID)
    }

    /// Добавляет выход в сессию один раз. `nonisolated`: вызывается исключительно из блоков
    /// `sessionQueue.async`, то есть не на `MainActor`, и трогает только
    /// `nonisolated(unsafe)`-свойства сессии.
    private nonisolated func ensureOutputConfigured() {
        guard !isSessionConfigured else { return }

        session.beginConfiguration()
        // Pitfall 5: `startRunning`/`stopRunning` внутри незакрытого `beginConfiguration()`
        // валят процесс `NSGenericException`. `defer` гарантирует закрытие на любом выходе,
        // включая ранние `guard`, до того как вызывающий код сможет позвать `startRunning()`.
        defer { session.commitConfiguration() }

        guard session.canAddOutput(output) else {
            logger.error("capture session refused audio output")
            return
        }
        output.audioSettings = CaptureSessionLogic.audioSettings()
        output.setSampleBufferDelegate(relay, queue: audioQueue)
        session.addOutput(output)

        isSessionConfigured = true
    }

    /// Гарантирует, что подключённый вход сессии соответствует желаемому UID. Пересобирает граф
    /// (`beginConfiguration`/`commitConfiguration`) только при реальном расхождении — повторный
    /// вызов с уже подключённым устройством не трогает сессию. Не запускается, пока сессия уже
    /// работает (AC7): смена входа применяется только к следующей сессии.
    nonisolated func ensureInputMatchesSelection(desiredUID: String?) {
        guard !session.isRunning else { return }

        guard let device = CaptureDeviceResolver.resolve(forUID: desiredUID) else {
            logger.error("no audio input device could be resolved")
            return
        }
        guard attachedInput?.device.uniqueID != device.uniqueID else { return }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            // Имени устройства в общедоступном системном логе быть не должно: `AVFoundation`
            // кладёт его в `localizedDescription`, а «мой микрофон называется так-то» —
            // принадлежит человеку, не диагностике. Домен и код ошибки для разбора достаточны
            // и ничего пользовательского не несут (REV-31).
            let failure = error as NSError
            let diagnostic = "\(failure.domain) \(failure.code)"
            logger.error("failed to open audio input device: \(diagnostic, privacy: .public)")
            return
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if let attachedInput {
            session.removeInput(attachedInput)
        }
        guard session.canAddInput(input) else {
            logger.error("capture session refused audio input")
            attachedInput = nil
            return
        }
        session.addInput(input)
        attachedInput = input
    }

    // MARK: - Ошибки запуска сессии

    /// Неудачный `startRunning()` не бросает исключение — Apple сообщает о нём через
    /// `AVCaptureSessionRuntimeErrorNotification`. Подписка снимается токеном
    /// `NotificationObserverToken` (тот же паттерн безопасного снятия, что и у прежнего
    /// бэкенда на `AVAudioEngineConfigurationChange`).
    func observeRuntimeErrors() {
        runtimeErrorObserver.replace(with: NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError,
            object: session,
            queue: .main
        ) { [weak self] notification in
            // Домен и код вместо `localizedDescription` (REV-31): в описании ошибки
            // AVFoundation называет устройство по имени, а имя микрофона человека — не то,
            // что приложение с обещанием приватности пишет в общедоступный системный лог.
            let failure = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            let diagnostic = failure.map { "\($0.domain) \($0.code)" } ?? "unknown error"
            Task { @MainActor [weak self] in
                self?.handleRuntimeError(diagnostic: diagnostic)
            }
        })
    }

    /// Запускает восстановление сессии (R11, AC6) вместо немедленного отказа — цикл живёт в
    /// `recoveryCoordinator`. `isCapturing == false` — уведомление пришло с опозданием после
    /// явной остановки, реагировать не на что.
    private func handleRuntimeError(diagnostic: String) {
        logger.error("capture session runtime error: \(diagnostic, privacy: .public)")
        guard isCapturing else { return }
        let desiredUID = selectedDeviceUID
        sessionQueue.async { [weak self] in
            guard let self else { return }
            // Система уже сама отцепила неисправный вход — обнуляем `attachedInput` один раз,
            // но не поверх уже идущего цикла: иначе потеряли бы ссылку на вход, который
            // предыдущая попытка уже добавила в сессию.
            if !self.recoveryCoordinator.isRecovering {
                self.attachedInput = nil
            }
            self.recoveryCoordinator.begin(
                queue: self.sessionQueue,
                attemptRebuild: { [weak self] in self?.rebuildAndStartSession(desiredUID: desiredUID) },
                report: { [weak self] outcome in
                    Task { @MainActor [weak self] in self?.reportRecoveryOutcome(outcome) }
                }
            )
        }
    }

    /// Одна попытка восстановления — тот же `CaptureDeviceResolver`, что и обычный старт (R9/AC4).
    /// Если вход уже был добавлен предыдущей попыткой, `ensureInputMatchesSelection` не трогает
    /// граф заново — повторяется только сам запуск.
    private nonisolated func rebuildAndStartSession(desiredUID: String?) -> DeviceChangeOutcome? {
        ensureInputMatchesSelection(desiredUID: desiredUID)

        guard let input = attachedInput else { return nil }
        startRunningAcceptingBuffers()
        guard session.isRunning else { return nil }
        return .resumed(deviceName: input.device.localizedName)
    }
}
