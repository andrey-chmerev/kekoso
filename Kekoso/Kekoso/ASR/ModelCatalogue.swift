//
//  ModelCatalogue.swift
//  Kekoso
//

import FluidAudio
import Foundation

/// Каталог моделей, которые Kekoso умеет ставить.
///
/// Отдельным файлом, а не внутри `ModelsLibraryView`: каталог — источник данных, а не деталь
/// одного экрана. Список, а не одна захардкоженная Parakeet: докачка других открытых моделей —
/// заявленное направление продукта (R1, R2), и раздел должен уметь показать вторую строку без
/// переписывания.
nonisolated enum ModelCatalogue {
    static let all: [ModelDescriptor] = [
        .parakeetTDTv3Int8Catalogued,
        .parakeetTdtCtc110m,
        .whisperLargeV3Turbo,
        .whisperSmall,
        .senseVoiceSmallInt8
    ]

    /// Модель по умолчанию — та, которой распознаёт конвейер. Онбординг продолжает ставить
    /// именно её независимо от состава каталога.
    static let defaultModel: ModelDescriptor = .parakeetTDTv3Int8Catalogued
}

/// Вендоры и лицензии, переиспользуемые несколькими записями каталога — заведены один раз,
/// чтобы имя и ссылка не разъезжались между моделями одного автора.
private nonisolated enum ModelCatalogueSources {
    static let nvidia = ModelVendor(name: "NVIDIA", logoAssetName: "VendorNVIDIA", fallbackSymbol: "cpu")
    static let openAI = ModelVendor(name: "OpenAI", logoAssetName: "VendorOpenAI", fallbackSymbol: "waveform")
    static let alibaba = ModelVendor(
        name: "FunAudioLLM / Alibaba",
        logoAssetName: "VendorAlibaba",
        fallbackSymbol: "globe"
    )

    static let ccBy4 = ModelLicense(
        name: "CC BY 4.0",
        url: URL(string: "https://creativecommons.org/licenses/by/4.0/")!
    )
    static let mit = ModelLicense(
        name: "MIT",
        url: URL(string: "https://huggingface.co/argmaxinc/whisperkit-coreml")!
    )
    static let funAsr = ModelLicense(
        name: "FunASR Model License",
        url: URL(string: "https://github.com/modelscope/FunASR/blob/main/MODEL_LICENSE")!
    )

    /// Замеры WER обеих Parakeet и SenseVoiceSmall — таблицы бенчмарков FluidAudio, той самой
    /// библиотеки, которой Kekoso и распознаёт этими моделями.
    static let fluidAudioBenchmarks = URL(
        string: "https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md"
    )!

    /// Источник WER Parakeet TDT-CTC 110M — карточка репозитория FluidInference, откуда
    /// FluidAudio качает и сами веса (`Repo.parakeetTdtCtc110m`).
    static let parakeetCtc110mMetricsSource = URL(string: "https://huggingface.co/FluidInference/parakeet-tdt-ctc-110m-coreml")!

    /// Источник WER сжатого Whisper large-v3-turbo: статья WhisperKit (ICML 2025), где
    /// измерен ровно наш вариант — large-v3-turbo, ужатый OD-MBP до 0.6 ГБ.
    static let whisperKitPaper = URL(string: "https://arxiv.org/abs/2507.10860")!

    /// Источник WER Whisper small: прогоны argmax по LibriSpeech, выложенные датасетом.
    /// Число — среднее по 2620 записям test-clean из последнего прогона (`openai_whisper-small`,
    /// M2 Ultra); для сжатого до 216 МБ варианта отдельного прогона там нет, поэтому контекст
    /// метрики называет вещи своими именами.
    static let whisperKitEvals = URL(
        string: "https://huggingface.co/datasets/argmaxinc/whisperkit-evals/tree/main/WhisperKit/openai_whisper-small/librispeech"
    )!
}

/// Пять записей стартового каталога (R2).
///
/// **Числа сравнимы между собой — это условие, а не пожелание.** Колонки Quality и Speed стоят
/// в карточках друг под другом, и человек читает их как рейтинг: пять точек у одной модели
/// против трёх у другой. Пока WER брался у кого на каком датасете нашлось, а RTFx — с чужих
/// машин (M4 Pro у одной модели, M2 у другой), это сравнение было ложным: 96.5× на M2 и 19.3×
/// на M4 Max говорят о разном железе, а не о разных моделях.
///
/// Поэтому весь каталог сведён к одной мерке:
/// - **Quality** — WER на LibriSpeech test-clean, у каждой записи со ссылкой на публикацию;
/// - **Speed** — RTFx нашего собственного прогона на M4 Max, один и тот же 28-секундный клип
///   для всех пяти моделей, прогретый кэш ANE (методика — `docs/benchmarks/model-speed.md`).
///
/// Единство мерки держится тестом `ModelCatalogueTests`, а не аккуратностью правок.
nonisolated extension ModelDescriptor {
    /// Тот же контракт установки, что и `ModelDescriptor.parakeetTDTv3Int8` (см.
    /// `FluidAudioModelStore.swift`) — идентификатор, каталог на диске, репозиторий и состав
    /// переиспользуются как есть, чтобы установка/проверка/удаление работали одинаково для обоих
    /// дескрипторов одной и той же модели. Отдельный экземпляр нужен только затем, чтобы не
    /// трогать плейсхолдерные продуктовые поля базового дескриптора — на него всё ещё завязаны
    /// `FluidAudioASREngine` и `AppEnvironment`.
    static let parakeetTDTv3Int8Catalogued = ModelDescriptor(
        identifier: ModelDescriptor.parakeetTDTv3Int8.identifier,
        displayName: ModelDescriptor.parakeetTDTv3Int8.displayName,
        directoryName: ModelDescriptor.parakeetTDTv3Int8.directoryName,
        repoRemotePath: ModelDescriptor.parakeetTDTv3Int8.repoRemotePath,
        componentPaths: ModelDescriptor.parakeetTDTv3Int8.componentPaths,
        approximateTotalSizeBytes: ModelDescriptor.parakeetTDTv3Int8.approximateTotalSizeBytes,
        family: .parakeet(.v3),
        vendor: ModelCatalogueSources.nvidia,
        license: ModelCatalogueSources.ccBy4,
        languageCount: 25,
        selectableLanguages: ASRLanguageCatalogue.parakeetV3,
        quality: ModelMetric(
            value: 2.5,
            context: "LibriSpeech test-clean",
            source: ModelCatalogueSources.fluidAudioBenchmarks
        ),
        speed: ModelMetric(value: 122.3, context: "M4 Max")
    )

    /// Parakeet TDT-CTC 110M (NVIDIA) — компактная англоязычная модель, ~217 МБ на диске.
    static let parakeetTdtCtc110m = ModelDescriptor(
        identifier: "parakeet-tdt-ctc-110m",
        displayName: "Parakeet TDT-CTC 110M",
        directoryName: Repo.parakeetTdtCtc110m.folderName,
        repoRemotePath: Repo.parakeetTdtCtc110m.remotePath,
        componentPaths: [
            ModelNames.ASR.preprocessorFile,
            ModelNames.ASR.decoderFile,
            ModelNames.ASR.jointFile,
            ModelNames.ASR.vocabularyFile
        ],
        approximateTotalSizeBytes: 217 * 1024 * 1024,
        family: .parakeet(.tdtCtc110m),
        vendor: ModelCatalogueSources.nvidia,
        license: ModelCatalogueSources.ccBy4,
        languageCount: 1,
        languageNote: Localized.text("English only"),
        quality: ModelMetric(
            value: 3.01,
            context: "LibriSpeech test-clean",
            source: ModelCatalogueSources.parakeetCtc110mMetricsSource
        ),
        speed: ModelMetric(value: 165.4, context: "M4 Max")
    )

    /// Whisper large-v3-turbo, сжатый вариант 632 МБ из `argmaxinc/whisperkit-coreml`
    /// (~616 МБ на диске).
    ///
    /// WER — из статьи WhisperKit (ICML 2025), где измерен ровно этот сжатый вариант.
    /// RTFx снят нами на M4 Max, методика — `docs/benchmarks/model-speed.md`. Оба Whisper
    /// упираются в одну и ту же стоимость окна декодирования, поэтому и дают почти одинаковые
    /// ≈19× — размер модели здесь решает не всё.
    static let whisperLargeV3Turbo = ModelDescriptor(
        identifier: "whisper-large-v3-turbo-632mb",
        displayName: "Whisper large-v3-turbo (632 MB)",
        directoryName: "openai_whisper-large-v3-v20240930_turbo_632MB",
        repoRemotePath: "argmaxinc/whisperkit-coreml",
        componentPaths: [],
        approximateTotalSizeBytes: 616 * 1024 * 1024,
        family: .whisper(variant: "large-v3-v20240930_turbo_632MB"),
        vendor: ModelCatalogueSources.openAI,
        license: ModelCatalogueSources.mit,
        languageCount: 99,
        selectableLanguages: ASRLanguageCatalogue.whisper,
        quality: ModelMetric(
            value: 1.96,
            context: "LibriSpeech test-clean",
            source: ModelCatalogueSources.whisperKitPaper
        ),
        speed: ModelMetric(value: 20.1, context: "M4 Max"),
        caution: Localized.text("""
            May invent words during silence or very short, quiet clips — a known Whisper behavior, \
            more noticeable on this compressed turbo variant (fewer decoder layers).
            """)
    )

    /// Whisper small, вариант 216 МБ из `argmaxinc/whisperkit-coreml` (~207 МБ на диске).
    ///
    /// WER — среднее по 2620 записям LibriSpeech test-clean из прогона argmax; их прогон снят на
    /// **несжатом** small, отдельного замера сжатого до 216 МБ варианта в открытом виде нет,
    /// и контекст метрики говорит об этом прямо, вместо того чтобы выдать чужое число за своё.
    /// RTFx снят нами на M4 Max (`docs/benchmarks/model-speed.md`).
    static let whisperSmall = ModelDescriptor(
        identifier: "whisper-small-216mb",
        displayName: "Whisper small (216 MB)",
        directoryName: "openai_whisper-small_216MB",
        repoRemotePath: "argmaxinc/whisperkit-coreml",
        componentPaths: [],
        approximateTotalSizeBytes: 207 * 1024 * 1024,
        family: .whisper(variant: "small_216MB"),
        vendor: ModelCatalogueSources.openAI,
        license: ModelCatalogueSources.mit,
        languageCount: 99,
        selectableLanguages: ASRLanguageCatalogue.whisper,
        quality: ModelMetric(
            value: 3.95,
            context: "LibriSpeech test-clean · uncompressed small",
            source: ModelCatalogueSources.whisperKitEvals
        ),
        speed: ModelMetric(value: 19.3, context: "M4 Max"),
        caution: Localized.text("""
            May invent words during silence or very short, quiet clips — a known Whisper behavior \
            worth expecting from any compact variant.
            """)
    )

    /// SenseVoiceSmall (int8, FunAudioLLM / Alibaba) — модель на пять языков, ~226 МБ на диске.
    ///
    /// **Пять, а не «50+», как пишет вендор.** Словарь модели (`vocab.json` той самой сборки,
    /// которую ставит FluidAudio) — 25 055 токенов, и кириллических среди них ноль: только
    /// латиница, хань, кана и хангыль. Языковые метки `<|ru|>`, `<|ar|>`, `<|hi|>` в словаре
    /// действительно есть, но выдать текст на этих письменностях модели нечем — русская речь
    /// выходит транслитерированной латиницей. Поэтому в карточке стоит перечисление языков,
    /// а не число вендора, и `caution` предупреждает об этом до установки (R17).
    ///
    /// WER — строка int8 из карточки той самой CoreML-сборки, которую ставит FluidAudio.
    /// RTFx снят нами на M4 Max (`docs/benchmarks/model-speed.md`) и он самый высокий в
    /// каталоге: модель неавторегрессивная и берёт клип целиком. Отсюда же её единственное
    /// неудобство — CoreML-препроцессор принимает не больше 30 секунд за раз, и длинную запись
    /// движок режет сам (`SenseVoiceChunkingLogic`).
    static let senseVoiceSmallInt8 = ModelDescriptor(
        identifier: "sensevoice-small-int8",
        displayName: "SenseVoiceSmall (int8)",
        directoryName: Repo.senseVoiceSmall.folderName,
        repoRemotePath: Repo.senseVoiceSmall.remotePath,
        componentPaths: [
            ModelNames.SenseVoice.preprocessorFile,
            ModelNames.SenseVoice.encoderInt8File,
            ModelNames.SenseVoice.vocabularyFile
        ],
        approximateTotalSizeBytes: 226 * 1024 * 1024,
        family: .senseVoice,
        vendor: ModelCatalogueSources.alibaba,
        license: ModelCatalogueSources.funAsr,
        languageCount: 5,
        languageNote: Localized.text("Chinese, Cantonese, English, Japanese, Korean"),
        quality: ModelMetric(
            value: 3.25,
            context: "LibriSpeech test-clean",
            source: ModelCatalogueSources.fluidAudioBenchmarks
        ),
        speed: ModelMetric(value: 247.5, context: "M4 Max"),
        caution: Localized.text("""
            The vendor advertises 50+ languages, but the model's vocabulary has no Cyrillic, \
            Arabic or Indic characters at all — Russian speech comes out transliterated into \
            Latin. Pick Whisper for those languages.
            """)
    )
}
