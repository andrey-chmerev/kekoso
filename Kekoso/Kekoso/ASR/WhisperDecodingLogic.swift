//
//  WhisperDecodingLogic.swift
//  Kekoso
//

import Foundation
import WhisperKit

/// Настройки декодирования Whisper по подсказке языка — вынесены из `WhisperKitASREngine`
/// отдельно, чтобы решение о языке проверялось тестами без весов модели на диске (тот же приём,
/// что и у `SenseVoiceChunkingLogic` рядом).
///
/// Здесь живёт единственное неочевидное решение этого пути: **отсутствие подсказки языка (`nil`)
/// означает автоопределение, и его нужно включать явно**. `DecodingOptions` по умолчанию
/// выставляет `usePrefillPrompt = true`, а `detectLanguage` при этом получает значение
/// `!usePrefillPrompt`, то есть `false` (`Configurations.swift`). В такой связке
/// `language == nil` — не «определи сам», а «английский»: `TextDecoder.prefillDecoderInputs`
/// подставляет в промпт `<|\(options.language ?? Constants.defaultLanguageCode)|>`, а
/// `Constants.defaultLanguageCode` — `"en"`. Русская диктовка при этом уезжала в английский
/// текст (модель выполняла задачу «расшифруй как английскую речь»).
///
/// С `detectLanguage = true` и `language == nil` WhisperKit делает отдельный проход
/// определения языка на первом окне и уже с ним перезаполняет промпт
/// (`TranscribeTask.decodeWithFallback`). Явная подсказка языка этот проход не запускает —
/// человек выбрал язык сам, лишний прогон декодера ему не нужен.
nonisolated enum WhisperDecodingLogic {
    /// - Parameter wordTimestamps: просить ли у модели времена отдельных слов. Диктовке они не
    ///   нужны — там текст сразу уходит под курсор, — а файловому распознаванию нужны всегда:
    ///   на них стоят и субтитры, и словарь, и лента реплик созвона. Стоят они лишнего прохода
    ///   выравнивания, поэтому включаются только там, где нужны.
    static func options(for language: ASRLanguage?, wordTimestamps: Bool = false) -> DecodingOptions {
        guard let code = language?.whisperLanguageCode else {
            return DecodingOptions(language: nil, detectLanguage: true, wordTimestamps: wordTimestamps)
        }
        return DecodingOptions(
            language: code,
            detectLanguage: false,
            wordTimestamps: wordTimestamps
        )
    }
}

/// Понимает ли Whisper этот язык. Код подставляется в спецтокен `<|xx|>`
/// (`TextDecoder.swift`), и незнакомый токенайзеру код — не «язык похуже», а падение
/// декодирования: подстановка отсутствующего токена ломает промпт целиком. Поэтому подсказка
/// проверяется по каталогу, а непрошедшая проверку деградирует в автоопределение — тот же
/// исход, что и у отсутствующей подсказки, вместо сорванной расшифровки.
///
/// `nonisolated`: без пометки расширение наследует дефолт проекта
/// (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`), и обращение к нему из метода actor'а
/// `WhisperKitASREngine` (не MainActor) не компилируется без `await`. Тот же приём, что
/// и у `nonisolated extension ModelDescriptor` в `ModelCatalogue.swift`.
nonisolated extension ASRLanguage {
    var whisperLanguageCode: String? {
        ASRLanguageCatalogue.entry(for: self) == nil ? nil : code
    }
}
