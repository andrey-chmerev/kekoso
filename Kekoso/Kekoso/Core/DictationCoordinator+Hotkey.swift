//
//  DictationCoordinator+Hotkey.swift
//  Kekoso
//

import Foundation
import os

/// Подписка на `HotkeyMonitor` — вынесена из `DictationCoordinator.swift` тем же приёмом, что
/// `+EngineSwap`/`+Translation`: координатор уже стоял у предела длины линтера, и правка одного
/// узкого места (REV-19) не повод раздувать основной файл.
extension DictationCoordinator {
    /// Синхронное решение «можно ли начинать сессию действием `action`» (REV-36) — единственное
    /// место, где сходятся все причины отказа старта. До этой правки `onPressStart` проверял
    /// только `activeSession == nil`, а `passesPreflightChecks()` и гейт перевода (переводчик
    /// собран, ключ `.ready`) срабатывали позже, внутри async `beginRecording()`:
    /// монитор получал `true` на старт, который координатор тут же отклонял без единой сессии, —
    /// автомат `ShortcutStateMachine` оставался уверенным, что запись идёт (тот же класс гонки,
    /// что REV-19, но шире: там причиной было только состояние сессии, здесь — ещё движок,
    /// смена модели и готовность перевода).
    /// Причину отказа уже сообщает проверка готовности.
    func admitRecording(action: ShortcutAction) -> Bool {
        // Молча, по R17: «новый старт записи в это время игнорируется, как сегодня во время
        // распознавания» — нетерпеливое второе нажатие в фазе обработки не повод для системного
        // баннера поверх чужого приложения (REV-60). Откат фантомной сессии в мониторе остаётся.
        guard activeSession == nil else {
            logger.info("shortcut ignored: the previous session is still finishing")
            return false
        }

        guard passesPreflightChecks() else { return false }

        guard TranslationStepLogic.needsTranslation(action: action) else { return true }

        // Один снимок `translationReadiness()` (REV-7, REV-24): он нужен и гейту ниже, и
        // сообщению об отказе, и снимку настроек сессии — а не трём независимым чтениям Keychain.
        let readiness = translationReadiness()
        guard translator != nil, case .ready(let settings) = readiness else {
            logger.info("shortcut ignored: translation is not configured")
            if let message = TranslationStepLogic.refusalMessage(for: readiness) {
                announce(message)
            }
            return false
        }

        // Снимок настроек — здесь, в момент нажатия (R10, REV-61), а не на доставке.
        sessionTranslationSettings = settings
        return true
    }

    /// Подписывается на хоткей и запускает мониторинг.
    ///
    /// `onPressStart` отвечает монитору синхронно, принят ли старт (REV-19/REV-36) — все
    /// проверки сведены в `admitRecording(action:)` выше, поэтому колбэк сам не решает ничего,
    /// только передаёт готовый ответ.
    ///
    /// Без этого ответа монитор не может отличить «старт принят, жди эффектов» от «старт
    /// отклонён» и оставлял бы автомат `ShortcutStateMachine` уверенным, что запись идёт, хотя
    /// координатор её не начинал вовсе: следующее нажатие читалось бы как отпускание и терялось,
    /// а нажатие после него — как повторный старт, тоже без эффекта. Перевод — с сессией до
    /// ~50 с — растянул это окно гонки на порядок против одной ASR-сессии, из-за чего и
    /// обнаружился (REV-19).
    func start() throws {
        hotkey.onPressStart = { [weak self] action in
            guard let self, self.admitRecording(action: action) else { return false }
            // Сессия занимается здесь же, синхронно (REV-56): `Task` ниже стартует позже любого
            // синхронного кода, уже стоящего в очереди главного потока, и незанятая сессия
            // оставляла бы окно для `beginEngineSwap()` между «принято» и «начато».
            let session = self.openSession(action: action)
            Task { @MainActor [weak self] in await self?.startCapture(session: session) }
            return true
        }
        hotkey.onPressEnd = { [weak self] in
            Task { @MainActor [weak self] in await self?.finishRecording() }
        }
        hotkey.onCancel = { [weak self] in
            Task { @MainActor [weak self] in self?.cancelRecording() }
        }
        try hotkey.start()
    }
}
