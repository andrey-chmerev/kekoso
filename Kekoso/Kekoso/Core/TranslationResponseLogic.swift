//
//  TranslationResponseLogic.swift
//  Kekoso
//

import Foundation

/// Чистые решения о том, что случилось с ответом переводчика: постобработка текста модели,
/// разбор HTTP-кода в доменную причину отказа, политика ретраев и тексты для человека.
/// Вынесено из `TranslationLogic` в отдельный файл по тому же принципу, что развёл
/// `DictationLogic`/`DictationCoordinator`: `TranslationLogic` строит запрос (промпт, бюджет
/// токенов), этот файл разбирает ответ — два независимых набора решений, каждый проверяется
/// тестами на голых данных, без сети (research.md ## API Design, «Эвристики постобработки»).
///
/// Follow: `Core/DictationLogic.swift` (`failureMessage(for:)`, `historyOutcome(from:)`) — тот же
/// приём «одна чистая функция = один пользовательский текст», разобранный по кейсам перечисления.
/// Приватные шаги (снятие обёрток, разбор `errorType`, backoff) вынесены в `private nonisolated
/// extension` ниже — тот же приём, что у `MCPSocketServer`/`AsrModelVersion` — чтобы публичный
/// интерфейс и его тесты читались отдельно от внутренней кухни, а тело типа не подпирало лимит
/// линтера (`type_body_length`).
nonisolated enum TranslationResponseLogic {
    // MARK: - Постобработка ответа (R13, R16, AC6, AC9)

    /// Приводит сырой ответ модели к тексту, который можно вставить, либо к причине, по которой
    /// это невозможно. Порядок проверок — дословно из research.md ## API Design: обрезка раньше
    /// пустоты (обрезанный ответ может быть непустым), эвристики очистки — до проверки на отказ
    /// и на длину (иначе фраза отказа внутри кавычек не распозналась бы).
    static func postProcess(
        content: String?,
        finishReason: String?,
        inputLength: Int
    ) -> Result<String, TranslationFailure> {
        if truncatedFinishReasons.contains(finishReason ?? "") {
            return .failure(.truncated)
        }
        guard let content else {
            return .failure(.empty)
        }

        var text = stripThinkBlocks(content)
        text = stripCodeFences(text)
        for _ in 0..<wrapperPasses {
            text = stripOneWrapperLayer(text)
        }
        text = collapseWhitespace(text)

        guard !text.isEmpty else {
            return .failure(.empty)
        }
        if isRefusal(text) {
            return .failure(.refused)
        }
        // Предохранитель по длине: только при достаточно длинном входе (research.md — короткие
        // фразы легитимно раздуваются в переводе, например одно слово в язык с падежами).
        if inputLength >= minInputLengthForLengthGuard, text.count > inputLength * maxExpansionRatio {
            return .failure(.refused)
        }
        return .success(text)
    }

    // MARK: - Разбор HTTP-ошибки (R16, AC7, AC8)

    /// Всё, что транспорт знает об ответе, до какой-либо доменной интерпретации — один параметр
    /// вместо пяти россыпью (изначальный плоский список раздувал `failure(...)` до
    /// `function_parameter_count`/`cyclomatic_complexity` линтера без единого дополнительного
    /// решения внутри: поля просто читались по отдельности). `model` и `now` остаются снаружи —
    /// это не свойства ответа, а контекст вызова (что запрашивали, когда классифицируем).
    nonisolated struct HTTPFailureContext: Equatable {
        let statusCode: Int
        let errorType: String?
        let hasBodyError: Bool
        let hasRateLimitHeaders: Bool
        let retryAfter: TimeInterval?
    }

    /// Классифицирует ответ транспорта в доменную причину отказа. `model` — id из запроса,
    /// нужен только для `.modelUnavailable`. `now` — параметр, а не `Date()` внутри: сброс
    /// квоты считается от него, и это обязано быть детерминированным в тестах.
    static func failure(_ context: HTTPFailureContext, model: String, now: Date = Date()) -> TranslationFailure {
        // Pitfall 1: генерация уже началась, HTTP-код (200) уже не несёт сигнала. Если тело
        // принесло осмысленный `error.code` (REV-28: он подставлен в `statusCode`), классификация
        // идёт по нему как по обычному статусу — 402 в теле значит то же, что 402 в заголовке.
        // Если кода нет или он неинформативен (`0`, `200` — REV-45), остаётся `errorType`/заголовки.
        if context.hasBodyError, !isInformativeHTTPStatus(context.statusCode) {
            return bodyEmbeddedFailure(context, now: now)
        }
        return statusCodeFailure(context, model: model, now: now)
    }

    /// Коды ошибок HTTP (4xx/5xx) — единственные, по которым `statusCodeFailure` умеет решать;
    /// всё остальное (`0`, `200`) в теле 200-го ответа — шум, а не сигнал.
    private static func isInformativeHTTPStatus(_ status: Int) -> Bool {
        (400..<600).contains(status)
    }

    private static func bodyEmbeddedFailure(_ context: HTTPFailureContext, now: Date) -> TranslationFailure {
        if context.hasRateLimitHeaders || context.errorType == rateLimitErrorType {
            return .freeQuotaExhausted(resetsAt: nextUTCMidnight(after: now))
        }
        return isProviderRelated(context.errorType) ? .noProviderUnderPrivacy : .server
    }

    private static func statusCodeFailure(
        _ context: HTTPFailureContext,
        model: String,
        now: Date
    ) -> TranslationFailure {
        switch context.statusCode {
        case 401:
            return .keyRejected
        case 402:
            return .noCredits
        case 403:
            // Модерация отклонила ввод (`metadata.flagged_input`, Pitfall 20, не логируется
            // нигде выше по стеку) — свой кейс, а не `.refused`: помеченный текст нельзя
            // отправлять повторно ни разу (R16, REV-5), в отличие от отказа модели переводить.
            return .inputFlagged
        case 429:
            if context.hasRateLimitHeaders || context.errorType == rateLimitErrorType {
                return .freeQuotaExhausted(resetsAt: nextUTCMidnight(after: now))
            }
            return .rateLimited(retryAfter: context.retryAfter)
        case 400:
            return .modelUnavailable(model)
        case 404:
            return isProviderRelated(context.errorType) ? .noProviderUnderPrivacy : .modelUnavailable(model)
        case 503:
            return isProviderRelated(context.errorType) ? .noProviderUnderPrivacy : .server
        default:
            return .server
        }
    }

    /// Транспортная ошибка `URLSession` за пределами HTTP-статуса — таймаут отдельно от прочих
    /// сетевых сбоев, потому что оба ведут к разным текстам и оба ретраятся одинаково.
    static func failure(urlError: URLError) -> TranslationFailure {
        urlError.code == .timedOut ? .timeout : .network
    }

    // MARK: - Ретраи (R16, R17)

    /// Итог решения о повторе — отдельный случай `retryWithShortPrompt`, а не `retry(after:)`
    /// с нулевой задержкой: укороченный промпт меняет тело следующего запроса, а не только
    /// момент его отправки, и вызывающая сторона обязана различать эти два действия явно.
    nonisolated enum RetryDecision: Equatable {
        case giveUp
        case retry(after: TimeInterval)
        case retryWithShortPrompt
    }

    /// Решает, повторять ли запрос. `retryAfter` — значение из свежего ответа (заголовок
    /// `Retry-After` или `resetsAt` минус `now`), берёт верх над встроенным в `.rateLimited`,
    /// если он есть — оно точнее знает текущий момент, чем то, что легло в `TranslationFailure`
    /// при первом разборе ответа.
    ///
    /// `hasRetriedShortPrompt` — отдельное состояние, не производное от `attempt` (REV-21):
    /// счётчик попыток общий на весь запрос и уже мог вырасти на сетевом ретрае до того, как
    /// модель впервые отказалась переводить, а укороченный промпт обязан достаться отказу ровно
    /// один раз вне зависимости от того, каким по счёту был этот отказ.
    static func retryDecision(
        _ failure: TranslationFailure,
        attempt: Int,
        retryAfter: TimeInterval?,
        hasRetriedShortPrompt: Bool = false
    ) -> RetryDecision {
        switch failure {
        case .refused:
            return hasRetriedShortPrompt ? .giveUp : .retryWithShortPrompt
        case .network, .server:
            return retryable(attempt: attempt, retryAfter: retryAfter)
        case .rateLimited(let embeddedRetryAfter):
            return retryable(attempt: attempt, retryAfter: retryAfter ?? embeddedRetryAfter)
        case .notConfigured, .keychainUnavailable, .keyRejected, .noCredits, .freeQuotaExhausted, .inputFlagged,
             .modelUnavailable, .noProviderUnderPrivacy, .truncated, .empty, .timeout:
            return .giveUp
        }
    }

    // MARK: - Тексты исходов (R18)

    /// Сообщение об исходе перевода — тонкая обёртка над `TranslationFailureText` (REV-30:
    /// тексты исходов вынесены в отдельный файл, этот упирался в лимит длины линтера). Единственный
    /// путь вызова (REV-47): и `deliveryPlan` ниже, и внешние потребители (тесты, будущий UI)
    /// идут через эту функцию, а не напрямую в `TranslationFailureText` — так текст исхода
    /// остаётся одной точкой правды независимо от того, кто его читает.
    static func failureMessage(_ failure: TranslationFailure) -> String {
        TranslationFailureText.message(for: failure)
    }

    // MARK: - План доставки (R18)

    /// Что уходит на вставку и в историю — успех и отказ различаются только источником `text`
    /// и `originalText`, но никогда не теряют исходный текст: при отказе `text` — это
    /// `original`, а `notice` объясняет, почему.
    nonisolated struct DeliveryPlan: Equatable {
        let text: String
        let originalText: String?
        let trace: TranslationTrace
        let notice: String?
    }

    /// Собирает план вставки и записи в историю из исхода перевода — единственное место, где
    /// решается, что человек увидит в поле ввода, а что — в раскрытой истории.
    static func deliveryPlan(
        original: String,
        targetLanguage: String,
        outcome: Result<TranslationResult, TranslationFailure>
    ) -> DeliveryPlan {
        switch outcome {
        case .success(let result):
            let trace = TranslationTrace(
                targetLanguage: targetLanguage,
                modelID: result.modelID,
                cost: result.cost,
                failureReason: nil
            )
            return DeliveryPlan(text: result.text, originalText: original, trace: trace, notice: nil)
        case .failure(let failure):
            let message = failureMessage(failure)
            let trace = TranslationTrace(
                targetLanguage: targetLanguage,
                modelID: nil,
                cost: nil,
                failureReason: message
            )
            return DeliveryPlan(text: original, originalText: nil, trace: trace, notice: message)
        }
    }
}

// MARK: - Постобработка: внутренняя кухня

private nonisolated extension TranslationResponseLogic {
    /// Причины, по которым обрезка ответа модели считается обрезкой лимитом токенов —
    /// три разных значения `finish_reason` у разных провайдеров OpenRouter несут один смысл
    /// (research.md Pitfall 18).
    static var truncatedFinishReasons: Set<String> { ["length", "max_tokens", "max_output_tokens"] }

    /// Порог входа для предохранителя по длине (REV-48) — короче него раздутие легитимно (одно
    /// слово в языке с падежами может занять несколько слов перевода), длиннее — это уже,
    /// скорее всего, болтовня модели, а не перевод.
    static let minInputLengthForLengthGuard = 20

    /// Во сколько раз перевод вправе быть длиннее входа, прежде чем это считается болтовнёй,
    /// а не переводом (REV-48) — тот же предохранитель, что и `minInputLengthForLengthGuard`.
    static let maxExpansionRatio = 3

    /// Открывающий и закрывающий тег блока рассуждений reasoning-модели, по отдельности —
    /// группа 1 несёт `/` у закрывающего тега (research.md Pitfall 16); группа 2 (имя) в матчинге
    /// не участвует — `think`/`thinking`/`reasoning` в этом паттерне уже равнозначны, только
    /// ограничивают, какие теги вообще считаются блоком рассуждений (REV-22: `<think>…</thinking>`
    /// закрывает открытый `<think>`, а не остаётся «незакрытым»).
    /// `stripThinkBlocks` идёт по найденным тегам вручную, а не единым нежадным регэкспом
    /// `<think>.*?</think>`: тот на вложенных одноимённых тегах (`<think>a <think>b</think>
    /// c</think>`) хватает первый попавшийся `</think>`, а не парный внешнему, и оставляет
    /// хвост рассуждений в тексте (REV-6).
    /// `static let`, а не `static var` (REV-46): `NSRegularExpression` компилирует паттерн при
    /// создании — вычисляемое свойство пересобирало бы его на каждый вызов `stripThinkBlocks`,
    /// то есть на каждый ответ модели в горячем пути перевода.
    static let thinkTagPattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: "<(/?)(think|thinking|reasoning)>", options: [.caseInsensitive]
    )

    /// Ярлык вида `Translation:`/`Перевод:` перед самим текстом — промпт просит модель не
    /// добавлять его (`guardScaffold`), но слабые модели всё равно дописывают (research.md
    /// Pitfall 21).
    /// `static let` по той же причине, что `thinkTagPattern` (REV-46) — компиляция регэкспа не
    /// повторяется на каждый ответ модели.
    static let labelPrefixPattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: "^(translation|translated text|output|перевод)\\s*:\\s*",
        options: [.caseInsensitive]
    )

    /// Парные кавычки, которыми модель иногда оборачивает ответ целиком — прямые, одинарные,
    /// угловые и типографские; порядок в списке не важен, снимается ровно одна пара за проход.
    static var quotePairs: [(open: Character, close: Character)] {
        [("\"", "\""), ("'", "'"), ("«", "»"), ("\u{201C}", "\u{201D}"), ("\u{2018}", "\u{2019}")]
    }

    /// Число проходов снятия обёрток (кавычки + ярлык) — ровно три, как в research.md: тройная
    /// обёртка снимается целиком, четвёртая остаётся.
    static var wrapperPasses: Int { 3 }

    /// Фразы отказа — по подстроке, без учёта регистра (research.md Edge Cases).
    static var refusalPhrases: [String] {
        ["i cannot translate", "i can't translate", "не могу перевести", "as an ai"]
    }

    /// Вырезает блоки рассуждений вместе с содержимым, включая вложенные одноимённые теги
    /// (нужна глубина, а не первое совпадение — REV-6) и незакрытые (от открывающего тега до
    /// конца текста: дальше в ответе модели только рассуждения, раз она сама не закрыла блок).
    /// Закрывающий тег без пары на верхнем уровне (сбой модели, не вложенность) — обычный шум,
    /// вырезается тоже, текст вокруг него остаётся.
    static func stripThinkBlocks(_ text: String) -> String {
        guard let thinkTagPattern else { return text }
        let source = text as NSString
        let matches = thinkTagPattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }

        var result = ""
        var cursor = 0
        var index = 0
        while index < matches.count {
            let tag = matches[index]
            result += source.substring(with: NSRange(location: cursor, length: tag.range.location - cursor))
            if isClosingThinkTag(tag) {
                cursor = tag.range.location + tag.range.length
                index += 1
                continue
            }
            if let closeIndex = matchingThinkCloseIndex(from: index + 1, in: matches) {
                let close = matches[closeIndex]
                cursor = close.range.location + close.range.length
                index = closeIndex + 1
            } else {
                cursor = source.length
                index = matches.count
            }
        }
        result += source.substring(from: cursor)
        return result
    }

    static func isClosingThinkTag(_ match: NSTextCheckingResult) -> Bool {
        match.range(at: 1).length > 0
    }

    /// Ищет закрывающий тег, считая вложенность внутри одной семьи `think`/`thinking`/`reasoning`
    /// (REV-22): три имени в `thinkTagPattern` — синонимы одного и того же поля рассуждений у
    /// разных моделей, а не различающиеся уровни вложенности, поэтому `<think>…</thinking>` —
    /// такая же парная пара, как `<think>…</think>`, и имя тега при сопоставлении не участвует
    /// вовсе. `depth` растёт на каждом открывающем теге семьи и падает на каждом закрывающем,
    /// найден — когда возвращается к нулю.
    static func matchingThinkCloseIndex(from start: Int, in matches: [NSTextCheckingResult]) -> Int? {
        var depth = 1
        var index = start
        while index < matches.count {
            depth += isClosingThinkTag(matches[index]) ? -1 : 1
            if depth == 0 { return index }
            index += 1
        }
        return nil
    }

    /// Тройной обратный апостроф с необязательной подписью языка на первой строке и такой же
    /// тройкой в конце — снимается один раз, до цикла снятия кавычек/ярлыка.
    static func stripCodeFences(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.hasPrefix("```") else { return result }
        if let newlineRange = result.range(of: "\n") {
            result.removeSubrange(result.startIndex..<newlineRange.upperBound)
        } else {
            result.removeFirst(3)
        }
        if result.hasSuffix("```") {
            result.removeLast(3)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripOneWrapperLayer(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        result = stripLabelPrefix(result)
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        result = stripPairedQuotes(result)
        return result
    }

    static func stripLabelPrefix(_ text: String) -> String {
        guard let labelPrefixPattern else { return text }
        let range = NSRange(text.startIndex..., in: text)
        guard
            let match = labelPrefixPattern.firstMatch(in: text, range: range),
            let matchRange = Range(match.range, in: text)
        else {
            return text
        }
        return String(text[matchRange.upperBound...])
    }

    static func stripPairedQuotes(_ text: String) -> String {
        guard text.count >= 2, let first = text.first, let last = text.last else { return text }
        for pair in quotePairs where first == pair.open && last == pair.close {
            return String(text.dropFirst().dropLast())
        }
        return text
    }

    static func collapseWhitespace(_ text: String) -> String {
        let collapsed = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isRefusal(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return refusalPhrases.contains { lowered.contains($0) }
    }
}

// MARK: - Разбор ошибки и ретраи: внутренняя кухня

private nonisolated extension TranslationResponseLogic {
    /// `errorType`, который OpenRouter кладёт в `error.metadata.error_type` при исчерпании
    /// дневной бесплатной квоты — единственный текстовый признак наряду с заголовками
    /// `X-RateLimit-*` (research.md Pitfall 5: заголовки приходят не всегда).
    static var rateLimitErrorType: String { "rate_limit_exceeded" }

    /// Максимум повторных попыток после первой неудачной — R16: «максимум две повторные
    /// попытки». `attempt` — номер уже сделанной попытки (1, 2, …); `attempt <= maxRetries`
    /// значит «после неё ещё можно повторить».
    static var maxRetries: Int { 2 }

    /// Потолок ожидания перед повтором — сервер или прокси может прислать `Retry-After` любой
    /// величины (часы, дни), а `await sleep(delay)` во время ожидания держит `activeSession`
    /// занятой и хоткей мёртвым: диктовка не отменяема по конструкции (research.md, REV-1).
    /// Дольше этого порога — не ждать, отдать оригинал сразу, а не повесить сессию до перезапуска.
    static let maxRetryAfter: TimeInterval = 10

    /// `no_endpoints` — буквальный `error_type` OpenRouter, когда `provider.data_collection:
    /// "deny"` не оставил ни одного провайдера; остальные упоминания провайдера в тексте ошибки
    /// ловятся подстрокой — формулировка не задокументирована жёстко (research.md Pitfall 11).
    static func isProviderRelated(_ errorType: String?) -> Bool {
        guard let errorType else { return false }
        return errorType == "no_endpoints" || errorType.contains("provider")
    }

    /// Ближайшая полночь UTC после `now` — квота сбрасывается по UTC, не по локальной полуночи
    /// (research.md Edge Cases): пользователь в Токио иначе решил бы, что квота ещё не обновилась.
    static func nextUTCMidnight(after now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current
        let startOfToday = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
    }

    /// Backoff первой повторной попытки (R16) — только когда сервер не назвал точное время сам.
    static let firstBackoff: TimeInterval = 1

    /// Backoff второй повторной попытки (R16) — та же оговорка, что у `firstBackoff`.
    static let secondBackoff: TimeInterval = 2

    /// Backoff по фиксированной лестнице (R16) — только когда сервер не назвал точное время сам;
    /// `Retry-After` точнее фиксированной лестницы и берёт верх, когда он есть.
    static func retryable(attempt: Int, retryAfter: TimeInterval?) -> RetryDecision {
        guard attempt <= maxRetries else { return .giveUp }
        if let retryAfter {
            return retryAfter > maxRetryAfter ? .giveUp : .retry(after: retryAfter)
        }
        return .retry(after: attempt == 1 ? firstBackoff : secondBackoff)
    }
}
