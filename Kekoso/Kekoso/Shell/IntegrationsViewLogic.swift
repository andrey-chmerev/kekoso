//
//  IntegrationsViewLogic.swift
//  Kekoso
//

import Foundation

/// Решения раздела «Integrations» (карточка ключа OpenRouter, R1–R4), вынесенные из вьюхи ради
/// теста без живой сети и живого Keychain — тот же приём, что `MCPViewLogic`.
///
/// Раздел решает ровно одну вещь: жив ли введённый ключ и сколько бесплатных запросов у него
/// осталось на сутки. Сам выбор модели и сборка запроса перевода — другая задача волны
/// (`TranslationLogic`/`OpenRouterTranslator`), этот тип её не касается.
nonisolated enum IntegrationsViewLogic {
    /// Остаток бесплатных запросов ключа за сутки (R3, `GET /key` → `free_model_daily_requests`).
    /// `remaining`/`limit` — `Optional`, потому что провод-источник (`OpenRouterKeyInfo`) их
    /// не гарантирует (нестрогое декодирование, Pitfall 5): ключ без бесплатной квоты вовсе
    /// (платный, без `free_model_daily_requests`) — не ошибка, а законный ответ сервера.
    struct KeyQuota: Equatable {
        let remaining: Int?
        let limit: Int?
        let isFreeTier: Bool
    }

    /// Что лежит в Keychain для ключа OpenRouter, увиденное карточкой (REV-38) — источник
    /// истины для видимости «Remove key» и для строки статуса. Меняется только по факту
    /// хранилища или по флагу отказа во время диктовки (REV-23), никогда — по исходу
    /// одной попытки «Verify»: тот описывается отдельно, `VerificationOutcome`, и сам по себе
    /// это состояние не трогает (см. `apply(outcome:to:)`).
    ///
    /// `verified(nil)` — отдельный случай, не то же самое, что «квота исчерпана» или «квота
    /// неизвестна из-за ошибки»: это ключ, который лежит в Keychain **с прошлого запуска**
    /// (`initialStatus`) и ещё не был переспрошен сетью в этом сеансе. Карточка обязана
    /// показать «Verified» без чисел, а не угадывать по молчанию free/paid — угадывание было бы
    /// нечестной подписью, которую человек мог бы принять за свежие данные.
    ///
    /// `rejectedDuringDictation` — сохранённый ключ был отвергнут сервером во время диктовки,
    /// не по нажатию «Verify» (REV-23): в Keychain всё ещё лежит именно этот ключ, поэтому
    /// «Remove key» обязана оставаться видимой и удалять именно его.
    ///
    /// `unreadable` — Keychain не ответил на чтение (REV-8, REV-42) — не то же самое, что
    /// «ключа нет»: раньше обе причины тонули в одном `.offline`/`.notSet`, и человек с рабочим
    /// ключом либо читал «нет связи с OpenRouter» про локальную проблему тома, либо видел
    /// пустую карточку.
    enum StoredKeyStatus: Equatable {
        case notSet
        case verified(KeyQuota?)
        case rejectedDuringDictation
        case unreadable
    }

    /// Итог одной попытки «Verify» (R2, REV-8, REV-38) — отдельно от `StoredKeyStatus`, потому
    /// что попытка и то, что лежит в Keychain, могут разойтись: отклонённый или неотправленный
    /// черновик не значит, что прежний рабочий ключ вдруг перестал быть сохранённым. Раньше оба
    /// смысла жили в одном `KeyStatus`, и `.rejected`/`.offline` по ошибке перезаписывали
    /// `.verified` — «Remove key» после отвергнутого черновика удаляла настоящий рабочий ключ.
    ///
    /// `verify` не пишет в хранилище сама и никогда не возвращает `.storeWriteFailed` — это
    /// исход `commit`, отдельного шага после успешной сети (REV-2, REV-8): между ответом сети
    /// и записью вызывающая сторона (`IntegrationsView`) успевает свериться с токеном поколения
    /// операции.
    enum VerificationOutcome: Equatable {
        case accepted(KeyQuota)
        case rejected
        case offline
        case storeWriteFailed
    }

    /// Ключ без пробельных символов по краям — человек может скопировать его вместе с
    /// переносом строки из письма или окна терминала.
    static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Состояние карточки при открытии раздела, без сетевого вызова — тонкое отображение
    /// `APIKeyStoring.readState()` (REV-42) поверх флага отказа во время диктовки. Квота ключа,
    /// лежащего с прошлого раза, узнаётся исключительно через `verify` (R2/R3): `GET /key` —
    /// сервисный вызов, который карточка не обязана делать при каждом открытии.
    ///
    /// `keyRejected` (REV-23) — сохранённый ключ мог быть отвергнут сервером во время диктовки,
    /// не по нажатию «Verify»: без этого параметра карточка при следующем открытии показывала бы
    /// «Verified» для ключа, про который уже известно, что он не работает. Default `{ false }` —
    /// для мест без наблюдателя (превью, синтетический прогон).
    static func initialStatus(store: any APIKeyStoring, keyRejected: () -> Bool = { false }) -> StoredKeyStatus {
        switch store.readState() {
        case .absent:
            return .notSet
        case .unreadable:
            return .unreadable
        case .present:
            return keyRejected() ? .rejectedDuringDictation : .verified(nil)
        }
    }

    /// Решает, стоит ли очищать поле ввода после успешного `commit` (REV-26): если человек уже
    /// начал набирать новый ключ поверх только что проверенного, символы не должны пропасть.
    /// `verifiedRawKey` — снимок поля, сделанный до сетевого `await` (`performVerify`); если
    /// текущее содержимое поля с тех пор не изменилось, значит человек ничего не печатал, и
    /// поле безопасно очистить.
    static func shouldClearInput(keyInput: String, verifiedRawKey: String) -> Bool {
        keyInput == verifiedRawKey
    }

    /// Проверяет ключ по `GET /key` (R2) — только сеть, никакой записи в Keychain. Запись —
    /// отдельный шаг (`commit`), который вызывающая сторона делает после проверки токена
    /// поколения операции (REV-2).
    ///
    /// `OpenRouterRequestError` со статусом 401/403 — сервер прямо назвал ключ недействительным
    /// (`invalid_credentials`/`invalid_api_key` в доках OpenRouter), это `.rejected`. Любой
    /// другой `OpenRouterRequestError` (5xx, разбор ответа не удался) — не приговор ключу, а
    /// временная невозможность его проверить, тот же смысл, что и обрыв сети, поэтому оба
    /// случая сворачиваются в `.offline`: карточка не должна стирать рабочий ключ из-за
    /// пятисотки сервера.
    static func verify(rawKey: String, api: any OpenRouterAPI) async -> VerificationOutcome {
        let key = normalizeKey(rawKey)
        do {
            let info = try await api.keyInfo(apiKey: key)
            return .accepted(KeyQuota(
                remaining: info.freeModelDailyRequests?.remaining,
                limit: info.freeModelDailyRequests?.limit,
                isFreeTier: info.isFreeTier ?? false
            ))
        } catch let error as OpenRouterRequestError {
            return (error.statusCode == 401 || error.statusCode == 403) ? .rejected : .offline
        } catch {
            return .offline
        }
    }

    /// Записывает подтверждённый сетью ключ в Keychain — единственное место, которое туда
    /// пишет. Не async: `APIKeyStoring.write` синхронный, а разделение с `verify` нужно ровно
    /// затем, чтобы вызывающая сторона успела свериться с токеном поколения между ответом сети
    /// и этим шагом (REV-2) — не ради параллелизма самой записи. `.rejected`/`.offline`
    /// проходят насквозь без обращения к `store` — отклонённый или неотправленный черновик
    /// не имеет отношения к тому, что уже лежит в Keychain (REV-38).
    ///
    /// Возвращает исход попытки (`VerificationOutcome`), а не статус хранилища: раньше `commit`
    /// сразу отдавал `KeyStatus`, смешивая «как прошла проверка» с «что лежит в Keychain»,
    /// и `.rejected`/`.offline` по пути перезаписывали `.verified` — «Remove key» после
    /// отвергнутого черновика удаляла настоящий рабочий ключ. Теперь на статус хранилища
    /// влияет только `apply(outcome:to:)`, отдельным шагом на стороне вызывающей.
    static func commit(outcome: VerificationOutcome, rawKey: String, store: any APIKeyStoring) -> VerificationOutcome {
        guard case .accepted = outcome else {
            return outcome
        }
        do {
            try store.write(normalizeKey(rawKey))
            return outcome
        } catch {
            return .storeWriteFailed
        }
    }

    /// Применяет исход попытки к сохранённому статусу ключа (REV-38) — единственная связь
    /// между «как прошла проверка» и «что лежит в Keychain». Только `.accepted` двигает
    /// `stored` вперёд: сеть подтвердила новый ключ и `commit` его записал. `.rejected`/
    /// `.offline`/`.storeWriteFailed` оставляют `stored` как есть — ни один из них не меняет
    /// то, что физически лежит в хранилище.
    static func apply(outcome: VerificationOutcome, to stored: StoredKeyStatus) -> StoredKeyStatus {
        guard case .accepted(let quota) = outcome else {
            return stored
        }
        return .verified(quota)
    }

    /// Решает, применять ли результат `verify`/`commit` — если поколение операции изменилось
    /// с момента старта проверки (человек успел нажать «Remove key», пока шёл сетевой запрос),
    /// результат отбрасывается: ключ, который человек только что явно удалил, не должен
    /// воскреснуть из ответа, отправленного до удаления (REV-2).
    static func shouldApply(startedGeneration: Int, currentGeneration: Int) -> Bool {
        startedGeneration == currentGeneration
    }

    /// Текст, общий для «черновик отвергнут по нажатию Verify» и «сохранённый ключ отвергнут
    /// во время диктовки» (REV-23, REV-38) — обе ситуации говорят человеку одно и то же:
    /// ключ, который проверяется прямо сейчас или уже лежит в Keychain, не работает.
    private static var rejectedKeyText: String {
        Localized.text("That key was rejected. Check it and try again.")
    }

    /// Текст статусной строки, когда сохранённый ключ был отвергнут сервером во время
    /// диктовки, не по нажатию «Verify» (REV-23) — та же строка, что и у отклонённого
    /// черновика (`attemptBannerText(.rejected)`).
    static var rejectedDuringDictationText: String { rejectedKeyText }

    /// Текст статусной строки, когда Keychain не ответил на чтение сохранённого ключа
    /// (REV-8, REV-42) — единственное место, где эта строка задана: `TranslationViewLogic.keyUnknownHint`
    /// ссылается сюда, а не копирует текст (CONV-1) — причина одна и та же, и два разных текста
    /// для неё выглядели бы как два разных диагноза.
    static var unreadableStoredKeyText: String {
        Localized.text("Couldn't read the saved key from Keychain.")
    }

    /// Баннер под кнопкой «Remove key», когда Keychain отказал на удалении (CONV-4, раунд 4) —
    /// здесь, а не в `IntegrationsView`, тем же правилом, что и остальные тексты карточки:
    /// каждая строка, которую видит человек, проверяется тестом без SwiftUI.
    static var removeFailedText: String {
        Localized.text("Couldn't remove the key. Try again.")
    }

    /// Текст баннера над полем — про исход последней попытки «Verify», не про то, что лежит
    /// в Keychain (REV-38): `.accepted` не показывает баннер вовсе, карточка уже отражает его
    /// через `StoredKeyStatus.verified`, выставленный `apply(outcome:to:)`, в строке статуса
    /// ниже. `nil` — вьюха не рисует баннер вовсе.
    static func attemptBannerText(_ outcome: VerificationOutcome) -> String? {
        switch outcome {
        case .accepted:
            return nil
        case .rejected:
            return rejectedKeyText
        case .offline:
            return Localized.text("Couldn't reach OpenRouter. Try again in a moment.")
        case .storeWriteFailed:
            return Localized.text("Verified, but the key couldn't be saved in Keychain.")
        }
    }

    /// Строка квоты под статусом «Verified» (R3): остаток и лимит всегда, подсказка про порог
    /// в 10 $ — только для бесплатного тарифа, где она вообще применима (у платного ключа лимит
    /// в 1000 запросов/сутки уже не действует).
    static func quotaText(_ quota: KeyQuota) -> String {
        guard let remaining = quota.remaining, let limit = quota.limit else {
            return Localized.text("Verified. Free quota isn't reported for this key.")
        }
        let usage = Localized.text("\(remaining) of \(limit) free requests left today")
        guard quota.isFreeTier else { return usage }
        return usage + " " + Localized.text("Add $10 of credits once to raise the daily limit to 1000.")
    }

    static var dataDisclosureText: String {
        Localized.text("""
            OpenRouter profiles send the prompt and text to OpenRouter and the selected provider. \
            Verify sends your key to openrouter.ai. Dictation modes loads the model list from there. \
            Audio never leaves this Mac.
            """)
    }

    /// Политика приватности OpenRouter — ссылка внизу карточки (R4). `URL?`, не `guard`/
    /// `preconditionFailure`, по образцу `AboutView.Attribution.engineLicenseURL`: карточка
    /// просто не рисует `Link`, если строка когда-нибудь окажется невалидной, а не падает.
    static let privacyPolicyURL = URL(string: "https://openrouter.ai/privacy")
}
