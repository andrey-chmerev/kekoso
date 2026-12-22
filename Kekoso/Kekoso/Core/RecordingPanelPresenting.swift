//
//  RecordingPanelPresenting.swift
//  Kekoso
//

import Foundation

/// Панель записи — за протоколом, чтобы конвейер тестировался без окон на экране.
@MainActor
protocol RecordingPanelPresenting: AnyObject {
    func show(phase: RecordingPanelPhase)
    func hide()
    func showProcessing()
    func setDictationProfile(_ profile: DictationProfileLabel?)
    func updateDictation(_ feedback: DictationFeedback)
    func finishDictation(pasted: Bool, rewrite: RewriteTrace?)

    /// Показывает панель для записи созвона — со своей волной и своим сочетанием клавиш.
    /// Диктовка её не зовёт; в протоколе она потому, что панель у приложения одна и за
    /// протоколом её держит тот же шов.
    func showCall(phase: RecordingPanelPhase, level: @escaping () -> Float)

    /// Ненавязчивое уведомление под волной — подпись, а не алерт и не ошибка (REV-2, AC4/AC6):
    /// например, что запись идёт не с того устройства, что было выбрано.
    func showNotice(_ text: String)
}

extension RecordingPanelPresenting {
    func setDictationProfile(_ profile: DictationProfileLabel?) {}
    func updateDictation(_ feedback: DictationFeedback) {}
    func finishDictation(pasted: Bool, rewrite: RewriteTrace?) { hide() }
}

extension RecordingPanel: RecordingPanelPresenting {}
