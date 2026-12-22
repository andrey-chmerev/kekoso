//
//  AudioThreadState.swift
//  Kekoso
//

import AVFoundation
import Foundation

// Типы в этом файле объединены одним свойством: к ним обращается **делегат захвата звука**
// (`captureOutput` у `AVCaptureAudioDataOutputSampleBufferDelegate` в `MicrophoneCapture.swift`),
// а он вызывается на аудио-потоке, не на `MainActor`. Поэтому все они живут вне изоляции актора
// и защищают своё состояние блокировкой. Вынесены из `MicrophoneCapture` отдельным файлом, чтобы
// эта граница была видна сразу, а не пряталась в хвосте пятисотстрочного файла.

/// Держатель токена наблюдателя `NotificationCenter`, живущий **вне изоляции актора**.
///
/// Нужен потому, что `deinit` вызывается на том потоке, который отпустил последнюю ссылку, —
/// а `MicrophoneCapture` изолирован `MainActor`, и снимать наблюдателя из его `deinit`
/// означало бы читать изолированное состояние с произвольного потока. На практике это давало
/// `EXC_BAD_ACCESS` внутри `removeObserver` с мусорным указателем.
///
/// Здесь же всё безопасно: обычный класс без изоляции, токен под блокировкой, и снятие
/// наблюдателя происходит в его собственном `deinit` — то есть ровно тогда, когда владелец
/// умер, и без обращения к владельцу.
final class NotificationObserverToken: @unchecked Sendable {
    private let lock = NSLock()
    private var token: NSObjectProtocol?

    /// Заменяет наблюдателя, снимая предыдущего.
    func replace(with newToken: NSObjectProtocol) {
        lock.lock()
        let previous = token
        token = newToken
        lock.unlock()

        if let previous {
            NotificationCenter.default.removeObserver(previous)
        }
    }

    deinit {
        if let token {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

/// Потокобезопасное хранилище состояния одной сессии записи. Делегат
/// `AVCaptureAudioDataOutput` вызывается на своей очереди доставки сэмплов, поэтому
/// мутируемое состояние сессии защищено блокировкой, а не изолировано через `MainActor`
/// вместе с остальным классом.
nonisolated final class CaptureBufferState: @unchecked Sendable {
    /// Что случилось при учёте одного буфера — всё, ради чего делегату вообще нужен ответ.
    /// Возвращается одной структурой, потому что считается за один заход под блокировкой
    /// (см. `record(_:)`).
    struct Observation: Equatable {
        /// Буфер принят. `false` — доставка остановлена (`suspendDelivery()`), то есть буфер
        /// принадлежит уже завершённой сессии и в запись не идёт.
        let wasAccepted: Bool

        /// Это первый принятый буфер сессии, каким бы он ни был. Признак того, что тэп жив и
        /// аудио течёт, независимо от содержимого.
        let isFirstBuffer: Bool

        /// В этом буфере впервые за сессию встретился ненулевой сэмпл.
        let becameLive: Bool

        static let dropped = Observation(wasAccepted: false, isFirstBuffer: false, becameLive: false)
    }

    private let lock = NSLock()
    private var samples: [Float] = []
    private var peak: Float = 0
    private var hasLiveSignal = false
    private var hasReceivedBuffer = false

    /// Принимаются ли буферы прямо сейчас (REV-26).
    ///
    /// Делегат работает на своей очереди и не знает, какой сессии принадлежит пришедший буфер:
    /// буфер, уже ушедший в доставку в момент остановки, теоретически может дописаться после
    /// сброса состояния следующим стартом — голова новой записи с хвостом предыдущей и
    /// преждевременный `onAudioFlowing` (панель прыгает из «подключаюсь…» в запись до первого
    /// настоящего буфера). Флаг проверяется ПОД ТОЙ ЖЕ блокировкой, что и запись сэмплов
    /// (`record(_:)`), поэтому «проверил и записал» неделимо, а стоит это ноль дополнительных
    /// захватов блокировки в real-time контексте. Гасится вместе с `stopRunning()`, загорается
    /// вместе с `startRunning()` — см. `MicrophoneCapture`, других путей к запуску сессии там
    /// нет. Изначально `true`: без запущенной сессии делегата не существует, и до первого
    /// старта флагу нечего гасить.
    private var isAcceptingBuffers = true

    /// Сообщали ли уже наружу о негодном формате в этой сессии. См. `observeUnusableFormat()`.
    private var hasReportedUnusableFormat = false

    /// Сбрасывает состояние перед новой сессией записи. Доставку не трогает: ею управляют
    /// `resumeDelivery()`/`suspendDelivery()` в паре с запуском и остановкой сессии.
    func reset() {
        lock.lock()
        samples.removeAll()
        peak = 0
        hasLiveSignal = false
        hasReceivedBuffer = false
        hasReportedUnusableFormat = false
        lock.unlock()
    }

    /// Включает приём буферов — зовётся вместе с запуском сессии.
    func resumeDelivery() {
        lock.lock()
        isAcceptingBuffers = true
        lock.unlock()
    }

    /// Останавливает приём буферов — зовётся вместе с остановкой сессии, до того как
    /// накопленные сэмплы будут забраны.
    func suspendDelivery() {
        lock.lock()
        isAcceptingBuffers = false
        lock.unlock()
    }

    /// Учитывает один буфер сессии: дописывает уже сведённые в моно 16 кГц сэмплы, обновляет
    /// пиковый уровень и сообщает, что при этом произошло.
    ///
    /// Один заход под блокировкой на весь буфер, а не три подряд: делегат вызывается ~95 раз в
    /// секунду в real-time контексте, где занятая очередь означает **молча** отброшенные
    /// сэмплы (Pitfall 1). Здесь же и проверка `isAcceptingBuffers` — неделимо с записью.
    func record(_ monoSamples: [Float]) -> Observation {
        lock.lock()
        defer { lock.unlock() }

        guard isAcceptingBuffers else { return .dropped }

        let isFirstBuffer = !hasReceivedBuffer
        hasReceivedBuffer = true

        var becameLive = false
        if !monoSamples.isEmpty {
            samples.append(contentsOf: monoSamples)
            peak = AudioCaptureLogic.peakLevel(monoSamples)
            if !hasLiveSignal, AudioCaptureLogic.containsLiveSignal(monoSamples) {
                hasLiveSignal = true
                becameLive = true
            }
        }

        return Observation(wasAccepted: true, isFirstBuffer: isFirstBuffer, becameLive: becameLive)
    }

    /// Возвращает `true` ровно один раз за сессию — на первом буфере, чей формат непригоден
    /// для записи. Пока доставка остановлена, не возвращает `true` никогда: негодный формат
    /// уже завершённой сессии не должен всплыть в следующей.
    ///
    /// Одноразовость здесь не экономия, а требование контекста: негодный формат приходит не с
    /// одним буфером, а со всеми подряд, десятки раз в секунду, и делегат захвата обязан
    /// оставаться максимально дешёвым (Pitfall 1 — занятая очередь означает молча отброшенные
    /// сэмплы). Один сигнал за сессию — ровно столько, сколько нужно экрану, чтобы объяснить
    /// человеку, почему волна плоская.
    func observeUnusableFormat() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isAcceptingBuffers, !hasReportedUnusableFormat else { return false }
        hasReportedUnusableFormat = true
        return true
    }

    /// Текущий пиковый уровень последнего буфера — то, что читает `levelProvider`.
    func currentLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }

    /// Забирает накопленные сэмплы и сбрасывает состояние для следующей сессии.
    func takeSamples() -> [Float] {
        lock.lock()
        let result = samples
        samples.removeAll()
        peak = 0
        hasLiveSignal = false
        hasReceivedBuffer = false
        hasReportedUnusableFormat = false
        lock.unlock()
        return result
    }
}
