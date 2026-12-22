//
//  DeviceChangeNoticeLogic.swift
//  Kekoso
//

import Foundation

/// Чем закончился `onDeviceChange` посреди записи (R11, AC6) — переводится в то, что реально
/// увидит человек. Третьего канала не заводим: `.resumed` идёт ненавязчивой подписью на панель
/// (она уже на экране во время записи), `.failed` — прежним путём через `appState.lastError`
/// (единственный существующий читаемый канал ошибок, чинить его целиком — вне этой задачи).
/// Вынесено чистой функцией специально, чтобы оба исхода проверялись без живого захвата и
/// без мокания `AppEnvironment.capture` (он не инжектируется).
nonisolated enum DeviceChangeNoticeLogic {
    /// Текст для панели при продолженной записи на новом устройстве. `nil`, если исход не
    /// `.resumed` — вызывающий код тогда просто ничего не показывает на панели.
    static func panelNotice(for outcome: DeviceChangeOutcome) -> String? {
        guard case .resumed(let deviceName) = outcome else { return nil }
        let name = deviceName ?? Localized.text("a different microphone")
        return Localized.text("Your microphone changed — now recording on \(name).")
    }

    /// Текст для `appState.lastError` при отказе. `nil`, если исход не `.failed` — `.resumed`
    /// ошибкой не считается (AC6: запись продолжается, а не обрывается молча).
    static func errorMessage(for outcome: DeviceChangeOutcome) -> String? {
        guard case .failed(let reason) = outcome else { return nil }
        return reason
    }
}
