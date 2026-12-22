//
//  ModelStore.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Ошибки установки/проверки моделей распознавания речи.
///
/// Разрыв соединения (`.interrupted`) и блокировка хоста корпоративным прокси/файрволом
/// (`.networkBlocked`) различаются намеренно: это разные ситуации для пользователя —
/// первая чинится повтором, вторая требует объяснения и альтернативного пути (например,
/// ручной установки), а не бесконечного прогресс-бара.
enum ModelStoreError: Error, Equatable {
    /// Не хватает свободного места на диске для загрузки модели.
    case insufficientDiskSpace(required: Int64, available: Int64)

    /// Соединение оборвалось в процессе загрузки (таймаут, потеря сети, случайный разрыв TCP).
    /// Повтор той же операции обычно докачивает недостающий хвост.
    case interrupted(reason: String)

    /// Хост недоступен так, что это похоже не на случайный обрыв, а на блокировку: DNS не
    /// резолвится, TLS-рукопожатие падает (перехват корпоративным прокси), сертификат не
    /// доверен. Пользователю нужно другое объяснение и путь — повтор либо ручная установка.
    case networkBlocked(reason: String)

    /// Сервер ответил кодом, который не является ни успехом (2xx), ни поддерживаемой докачкой.
    case unexpectedStatusCode(Int, path: String)

    /// Скачанный файл не совпал по размеру с ожидаемым — обрезан или раздут.
    case sizeMismatch(path: String, expected: Int64, actual: Int64)

    /// Контрольная сумма скачанного файла не совпала с ожидаемой. Файл уже удалён к моменту,
    /// когда эта ошибка выброшена — битая модель хуже отсутствующей.
    case checksumMismatch(path: String)

    /// Файл, который должен быть на диске после успешной установки, отсутствует — структурная
    /// проверка `verify(_:)` не прошла (см. её doc-комментарий в `FluidAudioModelStore`).
    case fileMissing(path: String)

    /// У модели ещё нет манифеста — она никогда не была полностью и успешно установлена
    /// через `download(_:progress:)`, поэтому `verify(_:)` нечего проверять.
    case manifestMissing

    /// Операция отменена (например, пользователь закрыл экран загрузки).
    case cancelled
}

/// Описание модели распознавания речи, которую умеет ставить/удалять/проверять `ModelStore`.
///
/// `directoryName`/`repoRemotePath`/`componentPaths` описывают модель на уровне репозитория
/// HuggingFace (для документации и как контракт типа), но с гибридной реализацией
/// (`FluidAudioModelStore`, см. её doc-комментарий) сами байты по этим путям больше не
/// резолвит собственный обходчик дерева — этим занимается `AsrModels.download` из FluidAudio.
nonisolated struct ModelDescriptor: Equatable, Sendable {
    let identifier: String
    let displayName: String

    /// Имя подкаталога внутри `ModelStorage.modelsDirectoryURL`, где будет жить модель.
    let directoryName: String

    /// `owner/repo` на HuggingFace, например `FluidInference/parakeet-tdt-0.6b-v3-coreml`.
    let repoRemotePath: String

    /// Верхнеуровневые пути внутри репозитория, обязательные для работы модели —
    /// документация состава модели (дублирует `AsrModels.requiredModelsV3`, см. doc-комментарий
    /// типа выше), не вход для резолва файлов.
    let componentPaths: [String]

    /// Приблизительный суммарный размер модели в байтах — используется для проверки
    /// свободного места на диске до начала загрузки.
    let approximateTotalSizeBytes: Int64

    /// Семейство (движок) модели — определяет установщик в `CompositeModelStore` (R6).
    let family: ModelFamily

    /// Автор весов — логотип и подпись в карточке Models library (R3, R16).
    let vendor: ModelVendor

    /// Лицензия весов — имя и ссылка, обязательна к показу в карточке и в About (R15).
    let license: ModelLicense

    /// Число языков, которые поддерживает модель.
    let languageCount: Int

    /// Уточнение к числу языков, если оно само по себе вводит в заблуждение (например,
    /// «в основном английский»). `nil`, если уточнять нечего.
    let languageNote: String?

    /// Языки, которые человек может назначить этой модели подсказкой в Models library.
    ///
    /// Пустой массив — «выбирать нечего», и это **не** то же самое, что «модель знает мало
    /// языков». Пустым он стоит там, где подсказка ничего не изменит: у одноязычной модели
    /// (Parakeet TDT-CTC 110M — только английский) и у той, чей движок подсказку не принимает
    /// вовсе (SenseVoice: `SenseVoiceManager.transcribe` не имеет параметра языка). Пикер в
    /// таком случае не показывается совсем — по тому же принципу, что и пикер языка строки
    /// очереди на уже идущей задаче (`TranscribeViewLogic.isLanguageEditable`): недоступный
    /// выбор честнее не предлагать, чем предложить без последствий.
    let selectableLanguages: [ASRLanguage]

    /// Метрика качества (WER). `nil`, если замер не снят — карточка покажет «not measured»,
    /// а не выдуманную шкалу (R5).
    let quality: ModelMetric?

    /// Метрика скорости (RTFx). `nil` по той же причине, что и `quality`.
    let speed: ModelMetric?

    /// Предупреждение к модели, которое нужно показать до установки (например, склонность
    /// Whisper к додумыванию текста на коротких и тихих репликах, R17). `nil`, если модели
    /// предупреждать не о чем.
    let caution: String?

    /// Явный инициализатор вместо синтезированного memberwise: девять продуктовых полей ниже
    /// получают дефолты, чтобы места конструирования каталога до их появления (`parakeetTDTv3Int8`
    /// и тестовые фикстуры) продолжали компилироваться без правок. Дефолты — заглушки, не
    /// продуктовые данные: реальные значения для стартового каталога заводит отдельная задача.
    init(
        identifier: String,
        displayName: String,
        directoryName: String,
        repoRemotePath: String,
        componentPaths: [String],
        approximateTotalSizeBytes: Int64,
        family: ModelFamily = .parakeet(.v3),
        vendor: ModelVendor = ModelVendor(name: "", logoAssetName: "", fallbackSymbol: "questionmark.circle"),
        license: ModelLicense = ModelLicense(name: "", url: URL(string: "https://kekoso.app")!),
        languageCount: Int = 0,
        languageNote: String? = nil,
        selectableLanguages: [ASRLanguage] = [],
        quality: ModelMetric? = nil,
        speed: ModelMetric? = nil,
        caution: String? = nil
    ) {
        self.identifier = identifier
        self.displayName = displayName
        self.directoryName = directoryName
        self.repoRemotePath = repoRemotePath
        self.componentPaths = componentPaths
        self.approximateTotalSizeBytes = approximateTotalSizeBytes
        self.family = family
        self.vendor = vendor
        self.license = license
        self.languageCount = languageCount
        self.languageNote = languageNote
        self.selectableLanguages = selectableLanguages
        self.quality = quality
        self.speed = speed
        self.caution = caution
    }
}

/// Фаза операции загрузки модели.
///
/// Отдельная фаза `.compiling` намеренно не сливается с `.downloading` — после докачки
/// последнего байта CoreML-модель ещё не готова к использованию (нужно заново выставить
/// флаг исключения из Time Machine и провалидировать разложенные файлы), и это занимает
/// заметное время. Без отдельной фазы пользователь видит прогресс-бар, застывший на 100%,
/// и решает, что приложение зависло.
nonisolated enum DownloadPhase: Equatable, Sendable {
    /// Идёт обход дерева репозитория, чтобы узнать точный список файлов и их размеры.
    case listing
    /// Идёт скачивание файлов модели. `completed`/`total` — счётчик файлов, а не байтов.
    case downloading(completed: Int, total: Int)
    /// Все файлы скачаны и проверены; идёт финальная раскладка (переисключение из бэкапа).
    case compiling
}

/// Снимок прогресса загрузки модели, передаваемый в колбэк `download(_:progress:)`.
struct DownloadProgress: Equatable, Sendable {
    let phase: DownloadPhase
    /// Доля выполнения в [0, 1], посчитанная по байтам (устойчивее к разнице в размерах
    /// файлов, чем доля по количеству файлов).
    let fractionCompleted: Double
}

/// Установка, проверка и удаление моделей распознавания речи на диске.
nonisolated protocol ModelStore {
    /// Модели из известного каталога, которые полностью установлены и прошли базовую
    /// структурную проверку присутствия файлов (см. `verify(_:)`).
    func installedModels() -> [ModelDescriptor]

    /// Скачивает модель. Докачка уже имеющихся на диске байт при повторном вызове после
    /// обрыва — на стороне библиотеки (`AsrModels.download` поддерживает `Range`/`If-Range`).
    /// Кидает `ModelStoreError` — конкретный кейс определяет, что показать пользователю и
    /// какое действие предложить (повтор / ручная установка).
    func download(
        _ model: ModelDescriptor,
        progress: @escaping (DownloadProgress) -> Void
    ) async throws

    /// Структурно проверяет, что все обязательные файлы установленной модели на месте.
    func verify(_ model: ModelDescriptor) throws

    /// Удаляет каталог модели с диска целиком. Не бросает ошибку, если модель уже отсутствует.
    func remove(_ model: ModelDescriptor) throws
}

// MARK: - Классификация сетевых ошибок

/// Различает обрыв соединения и блокировку хоста — см. doc-комментарий `ModelStoreError`.
///
/// Применяется к ошибкам, которые бросает `AsrModels.download` из FluidAudio: сырой
/// `URLError` долетает из её транспорта без изменений при исчерпании ретраев (см.
/// `RetryPolicy.withRetry` в пакете FluidAudio — финальная попытка перебрасывает исходную
/// ошибку как есть), поэтому классификация по кодам `URLError` работает и для гибрида.
nonisolated enum DownloadErrorClassifier {
    /// Коды `URLError`, которые означают "хост недоступен так, будто заблокирован":
    /// DNS не резолвится, TLS падает, сертификат не доверен. Типичная причина —
    /// корпоративный прокси/файрвол, перехватывающий или режущий трафик.
    private static let blockedCodes: Set<URLError.Code> = [
        .cannotFindHost,
        .cannotConnectToHost,
        .dnsLookupFailed,
        .secureConnectionFailed,
        .serverCertificateUntrusted,
        .serverCertificateHasBadDate,
        .serverCertificateNotYetValid,
        .serverCertificateHasUnknownRoot,
        .clientCertificateRejected,
        .appTransportSecurityRequiresSecureConnection
    ]

    /// Коды `URLError`, которые означают транзитный обрыв уже работавшего (или обычно
    /// работающего) соединения — повтор с докачкой обычно помогает.
    private static let interruptedCodes: Set<URLError.Code> = [
        .networkConnectionLost,
        .timedOut,
        .notConnectedToInternet,
        .dataNotAllowed,
        .internationalRoamingOff,
        .callIsActive
    ]

    static func classify(_ error: Error) -> ModelStoreError {
        if let urlError = error as? URLError {
            if urlError.code == .cancelled {
                return .cancelled
            }
            if blockedCodes.contains(urlError.code) {
                return .networkBlocked(reason: urlError.localizedDescription)
            }
            // Неизвестный код URLError трактуем как обрыв, а не блокировку — это более
            // безопасная сторона ошибки (предлагает повтор, а не пугает пользователя
            // формулировкой про блокировку без достаточных оснований).
            return .interrupted(reason: urlError.localizedDescription)
        }
        return .interrupted(reason: error.localizedDescription)
    }
}
