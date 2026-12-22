//
//  DictationCoordinator+Translation.swift
//  Kekoso
//

import Foundation
import os

/// Чистые решения шага перевода (нужен ли он сессии, что сказать при отказе на старте) —
/// вынесены из `DictationCoordinator` тем же приёмом, что `DictationCoordinator+EngineSwap.swift`:
/// координатор уже упирался в предел линтера на файл, и это не повод раздувать его правкой,
/// которая занята одним шагом конвейера. Сам допуск (`translator != nil`, `.ready`) живёт
/// в `admitRecording(action:)` — там же снимаются настройки сессии (REV-61).
nonisolated enum TranslationStepLogic {
    /// Действие сессии требует перевода результата (R11) — единственный признак; тип действия
    /// сам себе документация, отдельного флага-дублёра не заводится.
    static func needsTranslation(action: ShortcutAction?) -> Bool {
        action == .translateDictation
    }

    /// Текст отказа хоткея перевода (REV-24) — «ключа нет» и «Keychain недоступен» звучат
    /// по-разному: второй не должен посылать человека добавлять ключ, который у него, возможно,
    /// уже есть, а всего лишь не прочитался с первой попытки. `nil` для `.ready` — вызывающая
    /// сторона (`beginRecording`) в этом случае ничего не объявляет, запись просто начинается.
    ///
    /// Текст для `.keychainUnavailable` берётся из `TranslationFailureText.message(for:)`
    /// (REV-37) — один и тот же случай («Keychain не читается») озвучивается на старте сессии
    /// (здесь) и на её финише (`translateIfNeeded`, `TranslationFailure.keychainUnavailable`),
    /// и до этой правки у каждого конца была своя копия строки, которые могли разойтись.
    static func refusalMessage(for readiness: TranslationReadiness) -> String? {
        switch readiness {
        case .ready:
            return nil
        case .notConfigured:
            return TranslationLogic.notConfiguredMessage
        case .keychainUnavailable:
            return TranslationFailureText.message(for: .keychainUnavailable)
        }
    }
}

/// Шаг перевода в `finishRecording()` — вынесен из основного файла тем же приёмом, что
/// `DictationCoordinator+EngineSwap.swift` (механический вынос, без изменения смысла).
extension DictationCoordinator {
    /// Переводит распознанный текст, если сессия начата `.translateDictation`; `nil` для
    /// обычной диктовки — вызывающая сторона (`finishRecording()`) доставляет в этом случае
    /// оригинал напрямую, без плана перевода.
    ///
    /// Настройки — снимок на момент нажатия (`sessionTranslationSettings`, R10, REV-61), а не
    /// повторное чтение: язык и модель, с которыми фраза началась, доводят её до конца, даже
    /// если человек поменял их в Translation, пока шла диктовка. Ключ снимком не является —
    /// `OpenRouterTranslator` читает его из Keychain на каждый запрос, и «ключ вынули» или
    /// «Keychain не ответил» (REV-37) приходят оттуда как `.notConfigured`/`.keychainUnavailable`.
    /// Отсутствие переводчика или снимка здесь — не рабочий путь (оба проверены
    /// в `admitRecording`), а страховка от разъехавшегося состояния.
    func translateIfNeeded(text: String, session: Int) async -> TranslationResponseLogic.DeliveryPlan? {
        guard TranslationStepLogic.needsTranslation(action: sessionAction) else { return nil }

        guard let translator, let settings = sessionTranslationSettings else {
            logger.error("translation skipped: no translator or settings snapshot for an admitted session")
            return TranslationResponseLogic.deliveryPlan(
                original: text,
                targetLanguage: "",
                outcome: .failure(.notConfigured)
            )
        }

        let request = TranslationRequest(
            text: text,
            sourceLanguage: settings.sourceLanguage,
            targetLanguage: settings.targetLanguage,
            model: settings.model,
            prompt: settings.prompt
        )

        let outcome: Result<TranslationResult, TranslationFailure>
        do {
            outcome = .success(try await translator.translate(request))
        } catch {
            logger.error("translation failed: \(String(describing: error), privacy: .public)")
            outcome = .failure(error)
        }

        // Сессия могла быть отменена (`cancelRecording()`), пока шёл перевод — у него нет своей
        // точки приостановки, поэтому `activeSession` меняется синхронно между двумя await'ами
        // этого файла и вызывающего `finishRecording()`. `finishRecording()` проверяет это ещё
        // раз сама — здесь достаточно не строить план для уже закрытой сессии.
        guard activeSession == session else { return nil }

        return TranslationResponseLogic.deliveryPlan(
            original: text,
            targetLanguage: settings.targetLanguage.code,
            outcome: outcome
        )
    }
}
