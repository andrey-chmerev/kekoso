//
//  AppPreferences.swift
//  Kekoso
//

import Foundation

/// Стадия пятишагового онбординга. Порядок кейсов задаёт порядок шагов и используется
/// для построения прогресс-бара — не переставляй кейсы местами.
nonisolated enum OnboardingStage: String, CaseIterable {
    case welcome, permissions, microphone, model, shortcut
}

/// Настройка оформления окна: следовать системе или зафиксировать конкретную тему.
nonisolated enum AppearanceSetting: String, CaseIterable {
    case system, light, dark
}

/// Типизированная обёртка над `UserDefaults` для настроек приложения и прогресса онбординга.
///
/// Онбординг возобновляемый: на шаге загрузки модели скачивается ~483 МБ, и падение
/// приложения не должно откатывать пользователя в начало (см. `ModelStorage`, Pitfall 34).
/// Назначения хоткея выбираются отдельным экраном онбординга и затем меняются в настройках
/// в любой момент — оба использования читают/пишут один и тот же `shortcuts`.
///
/// Инициализируется инжектируемым `UserDefaults`, чтобы тесты работали на отдельном
/// suite, а не на `.standard`.
nonisolated struct AppPreferences {
    /// Приватные ключи UserDefaults — единственное место, где строковые ключи упоминаются.
    private enum Key {
        static let onboardingStage = "onboardingStage"
        static let onboardingCompleted = "onboardingCompleted"
        static let statsPeriod = "statsPeriod"
        static let inputDeviceUID = "inputDeviceUID"
        static let appearance = "appearance"
        static let interfaceLanguage = "interfaceLanguage"
        static let recordingWindow = "recordingWindow"
        static let activeModelIdentifier = "activeModelIdentifier"
        static let preparedModelIdentifiers = "preparedModelIdentifiers"
        static let modelLanguages = "modelLanguages"
        static let watchedFolderPath = "watchedFolderPath"
        static let watchedFolderProcessedFiles = "watchedFolderProcessedFiles"
        static let shortcutBindings = "shortcutBindings"
        static let historyRetention = "historyRetention"
        static let soundEffects = "soundEffects"
        static let soundEffectVolume = "soundEffectVolume"
        static let mcpEnabled = "mcpEnabled"
        static let mcpIntegrationAccess = "mcpIntegrationAccess"
        static let mcpProfileAccess = "mcpProfileAccess"
        static let mcpHistoryAccess = "mcpHistoryAccess"
        static let callRecordingConsentShown = "callRecordingConsentShown"
        static let callRecordingMascotEnabled = "callRecordingMascotEnabled"
        static let callRecordingMascotCharacter = "callRecordingMascotCharacter"
        static let translationSourceLanguage = "translationSourceLanguage"
        static let translationTargetLanguage = "translationTargetLanguage"
        static let translationModel = "translationModel"
        static let translationPrompt = "translationPrompt"
    }

    private let defaults: UserDefaults

    /// Включён по умолчанию: состояние долгой записи видно даже при закрытом окне Kekoso.
    var callRecordingMascotEnabled: Bool {
        get { defaults.object(forKey: Key.callRecordingMascotEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.callRecordingMascotEnabled) }
    }

    var callRecordingMascotCharacter: RecordingMascotCharacter {
        get {
            defaults.string(forKey: Key.callRecordingMascotCharacter)
                .flatMap(RecordingMascotCharacter.init(rawValue:)) ?? .fluffy
        }
        set { defaults.set(newValue.rawValue, forKey: Key.callRecordingMascotCharacter) }
    }

    /// Создаёт обёртку над переданным хранилищем. В продакшене — `.standard`,
    /// в тестах — отдельный `UserDefaults(suiteName:)`.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Возобновляем настройку с проверки клавиш, если в 1.x пользователь остановился
    /// на выборе режима клавиш или экране пробного периода. Неизвестный шаг ведёт в начало.
    var onboardingStage: OnboardingStage {
        get {
            guard let rawValue = defaults.string(forKey: Key.onboardingStage) else {
                return .welcome
            }
            if rawValue == "hotkeyMode" || rawValue == "trial" {
                return .shortcut
            }
            guard let stage = OnboardingStage(rawValue: rawValue) else {
                return .welcome
            }
            return stage
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.onboardingStage)
        }
    }

    /// Пройден ли онбординг целиком.
    var onboardingCompleted: Bool {
        get { defaults.bool(forKey: Key.onboardingCompleted) }
        set { defaults.set(newValue, forKey: Key.onboardingCompleted) }
    }

    /// Выбранный период статистики на главной. Запоминается между запусками: человек, который
    /// смотрит «за эту неделю», хочет видеть её и в следующий раз, а не выбирать заново.
    ///
    /// По умолчанию — текущая неделя: за день график состоит из одного столбика, а за всё время
    /// у нового пользователя он пуст.
    var statsPeriod: StatsPeriod {
        get {
            guard let rawValue = defaults.string(forKey: Key.statsPeriod),
                  let period = StatsPeriod(rawValue: rawValue) else {
                return .thisWeek
            }
            return period
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.statsPeriod)
        }
    }

    /// UID выбранного устройства ввода. `nil` означает системное устройство по умолчанию.
    var inputDeviceUID: String? {
        get { defaults.string(forKey: Key.inputDeviceUID) }
        set { defaults.set(newValue, forKey: Key.inputDeviceUID) }
    }

    /// Идентификатор активной модели распознавания. `nil` означает, что модель ещё не выбрана.
    var activeModelIdentifier: String? {
        get { defaults.string(forKey: Key.activeModelIdentifier) }
        set { defaults.set(newValue, forKey: Key.activeModelIdentifier) }
    }

    /// Модели, которые на этой машине уже хотя бы раз успешно поднялись (`prepare()`).
    ///
    /// Нужно ровно для честного текста в интерфейсе. Первая подготовка модели — это
    /// компиляция CoreML под Neural Engine, и она занимает минуты (Whisper large-v3-turbo —
    /// 2 мин 35 с, SenseVoiceSmall — около десяти минут на M4 Max), а вторая и все следующие
    /// укладываются в секунду: система кэширует результат компиляции. Отличить первый раз от
    /// последующих иначе нельзя — CoreML про своё кэширование ничего не рассказывает, — а без
    /// этого раздел либо пугает многоминутным ожиданием там, где его не будет, либо молчит
    /// там, где человек уже решил, что приложение зависло.
    ///
    /// Хранится списком, а не флагом на модель: моделей в каталоге пять, и список читается
    /// одним обращением к `UserDefaults` при каждой перерисовке карточек.
    var preparedModelIdentifiers: [String] {
        get { defaults.stringArray(forKey: Key.preparedModelIdentifiers) ?? [] }
        set { defaults.set(newValue, forKey: Key.preparedModelIdentifiers) }
    }

    /// Поднималась ли эта модель здесь раньше — то есть будет ли следующая подготовка быстрой.
    func hasPreparedModel(_ identifier: String) -> Bool {
        preparedModelIdentifiers.contains(identifier)
    }

    /// Запоминает, что модель успешно поднялась. Повторный вызов ничего не меняет.
    ///
    /// Не `mutating`: `defaults` — ссылочный тип, запись доходит до общего хранилища и из
    /// копии структуры (тот же приём, что и в `AppEnvironment.switchModel(to:)`).
    func markModelPrepared(_ identifier: String) {
        var identifiers = preparedModelIdentifiers
        guard !identifiers.contains(identifier) else { return }
        identifiers.append(identifier)
        defaults.set(identifiers, forKey: Key.preparedModelIdentifiers)
    }

    // MARK: - Язык распознавания у модели

    /// Подсказка языка, назначенная конкретной модели, — по идентификатору модели, кодом языка.
    ///
    /// Словарь, а не одно значение на приложение: языки у моделей разные (Whisper — сотня,
    /// Parakeet v3 — двадцать пять, SenseVoice подсказку не принимает вовсе), и общая настройка
    /// на всё приложение означала бы «немецкий», выбранный под Whisper, молча уехавший в
    /// Parakeet при следующем переключении модели.
    ///
    /// Отсутствие записи — `Auto` (движок определяет язык сам). Это состояние по умолчанию для
    /// **любой** модели, и записи для неё в `UserDefaults` в этом случае нет вовсе: `Auto`
    /// хранится отсутствием, а не строкой «auto», чтобы не заводить второе представление одного
    /// и того же.
    var modelLanguages: [String: String] {
        get { defaults.dictionary(forKey: Key.modelLanguages) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Key.modelLanguages) }
    }

    /// Язык, назначенный модели. `nil` — `Auto`, в том числе для кода, которого больше нет в
    /// каталоге языков: сохранённая настройка проверяется при чтении, а не принимается на веру
    /// (`ASRLanguageCatalogue.language(forCode:)`).
    func language(forModel identifier: String) -> ASRLanguage? {
        ASRLanguageCatalogue.language(forCode: modelLanguages[identifier])
    }

    /// Назначает модели язык; `nil` возвращает её к `Auto` и убирает запись.
    ///
    /// Не `mutating` — по той же причине, что и `markModelPrepared(_:)`: запись идёт в
    /// `defaults`, ссылочное хранилище, и доходит до него из копии структуры.
    func setLanguage(_ language: ASRLanguage?, forModel identifier: String) {
        var languages = modelLanguages
        languages[identifier] = language?.code
        defaults.set(languages, forKey: Key.modelLanguages)
    }

    /// Язык интерфейса, выбранный человеком. `nil` — «как в системе», значение по умолчанию.
    ///
    /// Отсутствие значения и осознанный выбор языка — разные состояния, и `nil` здесь не
    /// заглушка: человек, не трогавший настройку, обязан получать новый язык интерфейса
    /// вместе со сменой языка системы, а выбравший японский — оставаться на японском, даже
    /// если система переехала на немецкий. Сложи их в одно значение — и одно из двух обещаний
    /// придётся нарушить.
    ///
    /// Неизвестный код (запись от будущей версии, `defaults write` мимо приложения)
    /// деградирует в `nil`, то есть в язык системы, — тем же приёмом мягкого отказа, что
    /// у `appearance`.
    var interfaceLanguage: AppLanguage? {
        get {
            guard let rawValue = defaults.string(forKey: Key.interfaceLanguage) else {
                return nil
            }
            return AppLanguage(rawValue: rawValue)
        }
        set {
            guard let newValue else {
                defaults.removeObject(forKey: Key.interfaceLanguage)
                return
            }
            defaults.set(newValue.rawValue, forKey: Key.interfaceLanguage)
        }
    }

    /// Настройка оформления окна. Неизвестное или отсутствующее значение деградирует
    /// в `.dark`, а не приводит к креху.
    var appearance: AppearanceSetting {
        get {
            guard let rawValue = defaults.string(forKey: Key.appearance),
                  let setting = AppearanceSetting(rawValue: rawValue) else {
                return .dark
            }
            return setting
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.appearance)
        }
    }

    /// Вид окна записи (R1). Неизвестное или отсутствующее значение деградирует в `.classic`
    /// — тем же приёмом, что `appearance`: мусор от чужой версии или от
    /// `defaults write` не должен ронять показ панели посреди диктовки (AC17).
    ///
    /// Читается `RecordingPanel` в момент показа панели, а не при сборке окружения: показ —
    /// редкое событие (по разу на диктовку), и чтение `UserDefaults` там не в горячем пути,
    /// зато настройка применяется без перезапуска приложения.
    var recordingWindow: RecordingWindowStyle {
        get {
            guard let rawValue = defaults.string(forKey: Key.recordingWindow),
                  let style = RecordingWindowStyle(rawValue: rawValue) else {
                return .classic
            }
            return style
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.recordingWindow)
        }
    }

    /// Путь к папке-наблюдателю (R24, R25). `nil` — папка ни разу не выбиралась или была
    /// отключена; оба случая хранятся одним значением намеренно — различие «не выбрана» и
    /// «выбрана, но недоступна на диске» решает не хранилище, а
    /// `FolderWatchLogic.watchedFolderState(path:isReachable:)` при чтении, вместе с фактом
    /// достижимости, которого сам путь не несёт.
    ///
    /// Доступ, который даёт выбор в `NSOpenPanel`, переживает перезапуск без security-scoped
    /// bookmark: приложение не в App Sandbox (`ENABLE_APP_SANDBOX = NO`), а TCC хранит
    /// разрешение по паре (bundle id, путь) независимо от sandbox — то самое implied consent
    /// из research.md Pitfall 18 фиксируется системой один раз при выборе в панели и не
    /// привязано к времени жизни процесса.
    var watchedFolderPath: String? {
        get { defaults.string(forKey: Key.watchedFolderPath) }
        set { defaults.set(newValue, forKey: Key.watchedFolderPath) }
    }

    /// Список уже обработанных файлов папки-наблюдателя (R27, AC25) — переживает перезапуск
    /// приложения, иначе AC25 не выполнить: TCC-разрешение от `NSOpenPanel` само по себе не
    /// несёт памяти о том, что уже отправлено в очередь. Хранится JSON-массивом
    /// `FolderWatchLogic.ProcessedFileID`, а не списком голых строк — идентификатор уже несёт
    /// и путь, и размер (см. её doc-комментарий про пересохранённые файлы). Повреждённые или
    /// незнакомые данные (мусор от старой версии) деградируют в пустой список, а не в крех —
    /// та же осторожность, что у остальных полей этого файла.
    var watchedFolderProcessedFiles: [FolderWatchLogic.ProcessedFileID] {
        get {
            guard let data = defaults.data(forKey: Key.watchedFolderProcessedFiles),
                  let decoded = try? JSONDecoder().decode([FolderWatchLogic.ProcessedFileID].self, from: data) else {
                return []
            }
            return decoded
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.watchedFolderProcessedFiles)
        }
    }

    /// Назначения раздела настроек «Keyboard Shortcuts» (R5, R9, R13, R14) — какое действие
    /// каким жестом запускается. Хранится тем же приёмом, что `watchedFolderProcessedFiles`:
    /// JSON в `Data`, а не отдельными ключами на поле — набор кодируется/декодируется
    /// собственным `Codable` (`ShortcutBindings`), который уже умеет пропускать незнакомые
    /// действия по отдельности, не роняя остальные. Отсутствие ключа или брак при разборе
    /// (мусор от `defaults write`, несовместимая версия) деградирует в `ShortcutBindings.default`,
    /// а не в крех — та же осторожность, что у остальных полей этого файла.
    var shortcuts: ShortcutBindings {
        get {
            guard let data = defaults.data(forKey: Key.shortcutBindings),
                  let decoded = try? JSONDecoder().decode(ShortcutBindings.self, from: data) else {
                return .default
            }
            return decoded
        }
        set {
            // Кодирование `ShortcutBindings` не может бросить (примитивные поля, без вложенных
            // encode-побочек), но если бы бросило — запись пропускается молча, а не поверх
            // рабочего значения: лучше оставить прежний набор назначений, чем затереть его
            // недописанным мусором.
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.shortcutBindings)
        }
    }

    /// Сколько хранить историю на диске. Отсутствие ключа и неизвестное значение (мусор от
    /// `defaults write`, срок из будущей версии) деградируют в `.forever` — самое безопасное
    /// из значений: приложение, которое не поняло настройку, обязано ничего не удалять,
    /// а не удалять по догадке.
    var historyRetention: HistoryRetention {
        get {
            guard let rawValue = defaults.string(forKey: Key.historyRetention),
                  let retention = HistoryRetention(rawValue: rawValue) else {
                return .forever
            }
            return retention
        }
        set { defaults.set(newValue.rawValue, forKey: Key.historyRetention) }
    }

    /// Каким набором звуков обозначать границы записи. Отсутствие ключа — `.simple`:
    /// у диктовки, начатой сочетанием клавиш, звук — единственное подтверждение того, что
    /// микрофон открылся, когда панель записи выключена (вид `none`), поэтому по умолчанию
    /// он есть. Неизвестное значение деградирует туда же.
    var soundEffects: SoundEffectStyle {
        get {
            guard let rawValue = defaults.string(forKey: Key.soundEffects),
                  let style = SoundEffectStyle(rawValue: rawValue) else {
                return .simple
            }
            return style
        }
        set { defaults.set(newValue.rawValue, forKey: Key.soundEffects) }
    }

    /// Громкость звуков границ записи, 0…1. Отсутствие ключа — 0.7, а не 1.0: звук здесь —
    /// подсказка, а не событие, ради которого человек включил компьютер.
    ///
    /// `object(forKey:)`, а не `double(forKey:)`: последний отдаёт 0 и для «ключа нет», и для
    /// честно выбранной тишины, а это разные вещи — первую надо заменить умолчанием, вторую
    /// уважать.
    var soundEffectVolume: Double {
        get {
            guard let stored = defaults.object(forKey: Key.soundEffectVolume) as? Double else {
                return 0.7
            }
            return min(max(stored, 0), 1)
        }
        set { defaults.set(min(max(newValue, 0), 1), forKey: Key.soundEffectVolume) }
    }

    /// Отдавать ли инструменты MCP ИИ-агентам. По умолчанию — `false`: раздача доступа
    /// стороннему процессу не может включаться сама собой при первом запуске — только
    /// человек решает, что какой-то агент получит право звать `transcribe_file` (R23, AC22).
    /// Показывали ли человеку напоминание о том, что предупредить собеседников — его дело.
    ///
    /// Ровно один раз за всё время, а не перед каждой записью: повторяющееся предупреждение
    /// перестают читать после второго показа, и оно превращается в лишний клик перед созвоном.
    /// Сброс настроек возвращает напоминание — это осознанно: новая установка означает нового
    /// человека за этим Mac.
    var callRecordingConsentShown: Bool {
        get { defaults.bool(forKey: Key.callRecordingConsentShown) }
        set { defaults.set(newValue, forKey: Key.callRecordingConsentShown) }
    }

    var mcpEnabled: Bool {
        get { defaults.bool(forKey: Key.mcpEnabled) }
        set { defaults.set(newValue, forKey: Key.mcpEnabled) }
    }

    /// Разрешено ли подключённому агенту читать историю диктовки, расшифровки файлов и записи
    /// созвонов (`MCPHistoryTools`).
    ///
    /// Отдельный тумблер, а не часть `mcpEnabled`, и выключен по умолчанию (`bool(forKey:)`
    /// отдаёт `false` для незаписанного ключа — тот же приём умолчания, что у самого
    /// `mcpEnabled`). Причина в разнице цены ошибки: остальные инструменты каталога работают с
    /// тем, что человек сам передал агенту в этом вызове (файл, ссылка, слово словаря), а эти
    /// четыре открывают всё, что он когда-либо диктовал, — включая то, о чём он давно забыл.
    /// Включённый MCP не должен молча означать согласие на это.
    var mcpHistoryAccess: Bool {
        get { defaults.bool(forKey: Key.mcpHistoryAccess) }
        set { defaults.set(newValue, forKey: Key.mcpHistoryAccess) }
    }

    var mcpSpeakerAccess: Bool {
        get { defaults.bool(forKey: "mcpSpeakerAccess") }
        set { defaults.set(newValue, forKey: "mcpSpeakerAccess") }
    }
    var mcpIntegrationAccess: Bool {
        get { defaults.bool(forKey: Key.mcpIntegrationAccess) }
        set { defaults.set(newValue, forKey: Key.mcpIntegrationAccess) }
    }

    var mcpSetupAccess: Bool {
        get { defaults.bool(forKey: "mcpSetupAccess") }
        set { defaults.set(newValue, forKey: "mcpSetupAccess") }
    }

    var mcpProfileAccess: Bool {
        get { defaults.bool(forKey: Key.mcpProfileAccess) }
        set { defaults.set(newValue, forKey: Key.mcpProfileAccess) }
    }

    // MARK: - Перевод (R5, R10)

    /// Язык источника перевода. `nil` — определять автоматически, то же состояние по умолчанию
    /// для чистого хранилища. Неизвестный каталогу код деградирует в `nil` тем же приёмом,
    /// что `language(forModel:)`: сохранённая настройка проверяется при чтении, а не
    /// принимается на веру.
    var translationSourceLanguage: ASRLanguage? {
        get { ASRLanguageCatalogue.language(forCode: defaults.string(forKey: Key.translationSourceLanguage)) }
        set {
            guard let newValue else {
                defaults.removeObject(forKey: Key.translationSourceLanguage)
                return
            }
            defaults.set(newValue.code, forKey: Key.translationSourceLanguage)
        }
    }

    /// Язык, на который переводится текст. Отсутствие ключа и мусор (неизвестный код,
    /// устаревшая запись) деградируют в английский — тем же приёмом, что `appearance`
    /// и `recordingWindow`: пустое или чужое значение не должно ронять перевод.
    var translationTargetLanguage: ASRLanguage {
        get {
            ASRLanguageCatalogue.language(forCode: defaults.string(forKey: Key.translationTargetLanguage)) ?? .english
        }
        set { defaults.set(newValue.code, forKey: Key.translationTargetLanguage) }
    }

    /// Идентификатор модели OpenRouter для перевода. Отсутствие ключа или пустая строка
    /// (мусор от `defaults write`) деградируют в `TranslationLogic.defaultModel` — бесплатный
    /// вариант по умолчанию, а не крех на пустом идентификаторе модели.
    var translationModel: String {
        get {
            let stored = defaults.string(forKey: Key.translationModel) ?? ""
            return stored.isEmpty ? TranslationLogic.defaultModel : stored
        }
        set { defaults.set(newValue, forKey: Key.translationModel) }
    }

    /// Пользовательский промпт перевода. Отсутствие ключа или строка из одних пробелов
    /// деградируют в `nil`, то есть в промпт по умолчанию (`TranslationLogic.defaultPrompt`):
    /// пустое поле в настройках не должно застревать пустой строкой вместо родного текста.
    var translationPrompt: String? {
        get {
            guard let stored = defaults.string(forKey: Key.translationPrompt),
                  !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return stored
        }
        set {
            guard let newValue, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                defaults.removeObject(forKey: Key.translationPrompt)
                return
            }
            defaults.set(newValue, forKey: Key.translationPrompt)
        }
    }

    /// Собирает четыре настройки перевода в один снимок для `TranslationRequest` — ключа для
    /// этого нет: `TranslationSettings` живёт только как значение, читаемое в момент запроса.
    func translationSettings() -> TranslationSettings {
        TranslationSettings(
            sourceLanguage: translationSourceLanguage,
            targetLanguage: translationTargetLanguage,
            model: translationModel,
            prompt: translationPrompt
        )
    }
}
