//
//  TranslationFailureText.swift
//  Kekoso
//

import Foundation

/// Тексты исходов перевода для человека (R18) — вынесено из `TranslationResponseLogic` в
/// отдельный файл (REV-30): тот файл лежал ровно на лимите длины линтера в 500 строк без единой
/// строки запаса, а тексты исходов — самостоятельный кусок домена («что сказать человеку»),
/// отдельный от разбора ответа и политики ретраев, которые остаются в исходном файле.
///
/// Каждая ветка называет, что вставилось вместо перевода: R18 запрещает терять продиктованный
/// текст, и текст уведомления обязан это подтверждать, а не просто называть причину.
///
/// Разложено на три категории (настройка/ключ, локальная обработка ответа, транспорт) — один
/// четырнадцатибраншевый `switch` упирался в `cyclomatic_complexity` линтера без единого лишнего
/// решения внутри, а деление по происхождению отказа читается не хуже плоского списка.
nonisolated enum TranslationFailureText {
    /// Сообщение об исходе перевода — на английском, через `Localized.text`, по образцу
    /// `DictationLogic.failureMessage(for:)`.
    static func message(for failure: TranslationFailure) -> String {
        configurationMessage(failure) ?? processingMessage(failure) ?? transportMessage(failure)
    }

    private static func configurationMessage(_ failure: TranslationFailure) -> String? {
        switch failure {
        case .notConfigured:
            return TranslationLogic.notConfiguredMessage
        case .keychainUnavailable:
            // Дословно строка `TranslationStepLogic.refusalMessage(for: .keychainUnavailable)`
            // (REV-37) — один текст на оба конца сессии, чтобы они не могли разойтись.
            return Localized.text("Couldn't read the OpenRouter key from Keychain — try again in a moment.")
        case .keyRejected:
            return Localized.text(
                "Your OpenRouter key was rejected — check it in Integrations. The original text was inserted instead."
            )
        case .noCredits:
            // «Отрицательный баланс», а не «кредиты кончились»: 402 приходит и на бесплатные
            // модели именно при минусе на счёте (research.md Pitfall 4), а не при их отсутствии.
            return Localized.text("""
                Your OpenRouter balance is negative — add credits in Integrations. \
                The original text was inserted instead.
                """)
        case .freeQuotaExhausted:
            return Localized.text("""
                Today's free translation quota is used up — add $10 in OpenRouter credits for a much \
                higher daily limit, or wait for the reset at UTC midnight. The original text was inserted instead.
                """)
        case .modelUnavailable(let model):
            return Localized.text("""
                Model “\(model)” is unavailable — choose another one in Dictation modes. \
                The original text was inserted instead.
                """)
        case .noProviderUnderPrivacy:
            return Localized.text("""
                No provider serves this model without collecting data — choose another model. \
                The original text was inserted instead.
                """)
        default:
            return nil
        }
    }

    private static func processingMessage(_ failure: TranslationFailure) -> String? {
        switch failure {
        case .inputFlagged:
            return Localized.text(
                "OpenRouter's moderation flagged this text — the original was inserted instead."
            )
        case .refused:
            return Localized.text("The model refused to translate this — the original text was inserted instead.")
        case .truncated:
            return Localized.text(
                "The translation was cut off by the model's length limit — the original text was inserted instead."
            )
        case .empty:
            return Localized.text("The model returned nothing usable — the original text was inserted instead.")
        default:
            return nil
        }
    }

    /// Последнее звено цепочки `??` — покрывает `.rateLimited`/`.network`/`.timeout`/`.server`,
    /// оставшиеся после двух функций выше; `default` формально нужен для исчерпываемости
    /// `switch`, но по построению `message(for:)` до него не доходит ни для одного случая
    /// снаружи этих четырёх.
    private static func transportMessage(_ failure: TranslationFailure) -> String {
        switch failure {
        case .rateLimited:
            return Localized.text("OpenRouter is overloaded right now — the original text was inserted instead.")
        case .network:
            return Localized.text("There is no network connection — the original text was inserted instead.")
        case .timeout:
            return Localized.text("The translation request timed out — the original text was inserted instead.")
        default:
            return Localized.text("OpenRouter had a server error — the original text was inserted instead.")
        }
    }
}
