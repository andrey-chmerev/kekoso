//
//  CaptureDeviceResolver.swift
//  Kekoso
//

import AVFoundation
import Foundation

/// Резолвит `AVCaptureDevice` для желаемого UID (`nil` — системное умолчание). Вынесен из
/// `MicrophoneCapture` отдельным типом, потому что не зависит от состояния экземпляра
/// (`session`/`attachedInput`) — только от параметра и живого AVFoundation/CoreAudio, — и не
/// должен раздувать и без того длинный файл бэкенда захвата.
///
/// **Фолбэк на CoreAudio при резолве.** FB19024508 — открытый баг Apple: `AVCaptureDevice
/// (uniqueID:)`/`AVCaptureDevice.default(for:)` иногда отдают пустоту на macOS 26 beta, хотя
/// устройство физически подключено и видно через CoreAudio HAL. Заложено сразу, не «если
/// воспроизведётся»: при промахе прямого поиска резолв идёт через `AudioDeviceRegistry
/// .inputDevices()` + `AudioDeviceLogic.resolveSelection`, и уже резолвленный этим путём UID
/// пробуется в `AVCaptureDevice(uniqueID:)` ещё раз.
///
/// **Деградация без забывания (R9, AC4).** Искомого устройства может не быть в системе прямо
/// сейчас (AirPods в кейсе) — резолв деградирует на системное умолчание через `AudioDeviceLogic
/// .resolveSelection`, не бросая ошибку. Сохранённый выбор при этом хранит сам вызывающий код
/// (`MicrophoneCapture.selectedDeviceUID`) — этот тип ничего не запоминает.
/// **Автовыбор не спрашивает AVFoundation напрямую (R12).** `AVCaptureDevice.default(for:)`
/// отдаёт системное устройство ввода как есть — включая BlackHole или Loopback, если человек
/// поставил их системным входом. Для *явного* выбора это правильно, для *автоматического* —
/// нет: R12 запрещает выбирать виртуальные устройства «ни при первом запуске, ни как фолбэк».
/// Поэтому порядок обратный: сначала отфильтрованный резолв через `AudioDeviceLogic`, и только
/// если он не дал ничего И HAL при этом промолчал — системное умолчание как последний рубеж
/// (`shouldFallBackToSystemDefault`). Порядок здесь и есть смысл этого типа; поменяв его
/// местами, требование теряется молча.
nonisolated enum CaptureDeviceResolver {
    /// Резолв устройства по UID для живой сессии.
    static func resolve(forUID wantedUID: String?) -> AVCaptureDevice? {
        let scan = AudioDeviceRegistry.scanInputDevices()
        if case .answered(let available) = scan,
           let uid = resolvedUID(forUID: wantedUID, available: available),
           let device = AVCaptureDevice(uniqueID: uid) {
            return device
        }
        guard shouldFallBackToSystemDefault(scan: scan) else { return nil }
        return AVCaptureDevice.default(for: .audio)
    }

    /// Можно ли падать на системное умолчание AVFoundation, когда резолв ничего не дал (R12,
    /// REV-27, REV-43).
    ///
    /// `AVCaptureDevice.default(for:)` отдаёт системный вход **как есть** — включая BlackHole,
    /// если человек поставил его системным входом. Это готовый обход фильтра виртуальных, и
    /// разрешён он ровно в одном случае: HAL промолчал. Тогда сведений о железе нет вообще, и
    /// системное умолчание — единственный оставшийся источник, пусть и ненадёжный.
    ///
    /// Пустой ответ HAL таким случаем **не** является, хотя раньше считался (REV-43). HAL здесь
    /// авторитетнее AVFoundation, а не наоборот: FB19024508 — про то, что промахивается
    /// `AVCaptureDevice`, тогда как HAL устройство видит. Спрашивать менее надёжный источник
    /// после того, как более надёжный ответил «входов нет», — значит переспрашивать до
    /// устраивающего ответа, и именно этим виртуальное устройство проезжало мимо фильтра.
    static func shouldFallBackToSystemDefault(scan: InputDeviceScan) -> Bool {
        scan == .unavailable
    }

    /// Какой UID должен получить захват. Отделено от `AVCaptureDevice` намеренно: живое
    /// AVFoundation в юнит-тесте не воспроизвести, а правило выбора — можно и нужно.
    ///
    /// `nil` на выходе означает «решать нечем» — вызывающий код падает на системное умолчание.
    static func resolvedUID(forUID wantedUID: String?, available: [AudioInputDevice]) -> String? {
        // Явный выбор пользователя фильтром не ограничивается: выбрал BlackHole руками —
        // значит так и хотел. Деградация исчезнувшего устройства живёт в `resolveSelection`.
        AudioDeviceLogic.resolveSelection(storedUID: wantedUID, available: available)?.uid
    }
}
