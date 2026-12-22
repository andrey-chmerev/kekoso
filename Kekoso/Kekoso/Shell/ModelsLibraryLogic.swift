//
//  ModelsLibraryLogic.swift
//  Kekoso
//

import Foundation

/// Одна строка списка моделей.
struct ModelRow: Equatable, Identifiable {
    let descriptor: ModelDescriptor
    let isInstalled: Bool
    let isActive: Bool

    var id: String { descriptor.identifier }
}

/// Действие, доступное в строке модели. Вью только рисует то, что вернула
/// `ModelsLibraryLogic.actions(for:)` — она не решает сама, какую кнопку показать.
enum ModelRowAction: Equatable, Hashable {
    case download
    case makeActive
    case remove
}

/// Доступность действия «Make active». Причина недоступности — обязательный английский
/// текст для интерфейса (AC5): пользователю мало знать, что кнопка не работает, нужно знать
/// почему.
enum ModelRowActionAvailability: Equatable {
    case available
    case unavailable(reason: String)

    /// Текст объяснения, если действие недоступно. Нужен интерфейсу, чтобы показать причину
    /// рядом с погашенной кнопкой: недоступное действие без объяснения — это тупик, в котором
    /// человек не понимает, что сделал не так (AC5).
    var unavailabilityReason: String? {
        guard case .unavailable(let reason) = self else { return nil }
        return reason
    }
}

/// Что происходит со строкой во время переключения активной модели. Отдельно от
/// `ModelDownloadState`: загрузка и подъём движка — разные операции с разными исходами, и
/// смешивать их в одном перечислении значило бы показывать человеку прогресс загрузки там,
/// где на самом деле компилируется CoreML-модель.
nonisolated enum ModelSwitchUIState: Equatable {
    /// Движок поднимается.
    ///
    /// `startedAt` нужен, чтобы показать, сколько уже идёт ожидание: прогресса CoreML не
    /// сообщает вовсе, и единственное честное «процесс жив» — это идущие часы.
    /// `isFirstPreparation` различает первую подготовку модели (минуты компиляции под Neural
    /// Engine) и любую следующую (около секунды) — тексты у них разные, потому что и ожидание
    /// разное.
    case switching(startedAt: Date, isFirstPreparation: Bool)

    /// Переключение не состоялось: идёт запись либо `prepare()` провалился. `message` —
    /// готовый текст из `ModelSwitchOutcome`.
    case failed(message: String)
}

/// Правила раздела Models library.
nonisolated enum ModelsLibraryLogic {
    /// Поднимать ли конвейер диктовки после успешной загрузки модели. Только когда библиотека
    /// была пуста: конвейер при запуске без моделей не поднимается вовсе
    /// (`AppEnvironment.activateDictation`), а первая установленная модель становится активной
    /// по `ActiveModelLogic.resolve` без кнопки «Make active» — то есть без этого шага хоткей
    /// молчал бы до перезапуска. В непустой библиотеке новая модель активной не становится, и
    /// работающий конвейер трогать незачем.
    static func startsPipeline(afterInstallInto libraryWasEmpty: Bool) -> Bool {
        libraryWasEmpty
    }

    /// Строки списка: весь каталог, с отметками об установке и об активной модели.
    ///
    /// Показывается **весь** каталог, а не только установленное: раздел, из которого исчезает
    /// удалённая модель, не даёт её вернуть, и пустой экран после удаления выглядит как
    /// поломка вместо приглашения скачать заново.
    ///
    /// `active` — модель, которой сейчас распознаёт конвейер (резолвится
    /// `ActiveModelLogic.resolve(stored:installed:)` из `AppPreferences.activeModelIdentifier`),
    /// а не модель по умолчанию из каталога: `ModelCatalogue.defaultModel` — это лишь та,
    /// которую предлагает поставить онбординг, и после первого же переключения это разные вещи.
    static func rows(
        installed: [ModelDescriptor],
        active: ModelDescriptor? = nil,
        catalogue: [ModelDescriptor] = ModelCatalogue.all
    ) -> [ModelRow] {
        catalogue.map { descriptor in
            ModelRow(
                descriptor: descriptor,
                isInstalled: installed.contains { $0.identifier == descriptor.identifier },
                isActive: descriptor.identifier == active?.identifier
            )
        }
    }

    /// Строки списка с активной моделью, разрешённой прямо из сохранённого идентификатора
    /// (AC4): то же `ActiveModelLogic.resolve(stored:installed:)`, которым конвейер
    /// распознавания выбирает движок, поэтому бейдж «active» в карточке и фактически
    /// работающая модель — никогда не расходятся, и выбор переживает перезапуск приложения.
    static func rows(
        installed: [ModelDescriptor],
        activeModelIdentifier: String?,
        catalogue: [ModelDescriptor] = ModelCatalogue.all
    ) -> [ModelRow] {
        rows(
            installed: installed,
            active: ActiveModelLogic.resolve(stored: activeModelIdentifier, installed: installed),
            catalogue: catalogue
        )
    }

    /// Подпись числа языков карточки (R3). Заметка вендора (например «English only») заменяет
    /// число, а не дополняет его — вендор уже сформулировал точнее, чем голое число языков
    /// умело бы сказать само. Без заметки — число словами, единственное/множественное.
    static func languageText(_ descriptor: ModelDescriptor) -> String {
        if let note = descriptor.languageNote {
            return note
        }
        return descriptor.languageCount == 1
            ? Localized.text("1 language")
            : Localized.text("\(descriptor.languageCount) languages")
    }

    // MARK: - Язык распознавания

    /// Показывать ли в карточке пикер языка.
    ///
    /// Не у каждой модели он имеет смысл: подсказка ничего не меняет у одноязычной модели и не
    /// доходит до движка, который её не принимает, — см. `ModelDescriptor.selectableLanguages`.
    /// Показать пикер там значило бы предложить выбор без последствий.
    static func isLanguageSelectable(_ descriptor: ModelDescriptor) -> Bool {
        !descriptor.selectableLanguages.isEmpty
    }

    /// Подпись пикера языка в карточке.
    static var languageLabel: String { Localized.text("Recognition language") }

    /// Объяснение к пикеру (подсказка при наведении): что делает `Auto` и зачем вообще
    /// называть язык самому. Умолчание — `Auto` у всех моделей, и человек вправе знать, от
    /// чего он отказывается, выбирая конкретный язык.
    static var languageHelp: String {
        Localized.text("""
            Auto lets the model work out the language itself. Naming one keeps it from drifting \
            into a similar language — and saves Whisper a detection pass.
            """)
    }

    /// Действия, доступные в строке (R3): не установленной модели — только Download,
    /// установленной не активной — Make active и Remove, активной — только Remove.
    static func actions(for row: ModelRow) -> [ModelRowAction] {
        guard row.isInstalled else { return [.download] }
        guard row.isActive else { return [.makeActive, .remove] }
        return [.remove]
    }

    /// Доступность Make active (R11, AC5). Переключать модель посреди записи нельзя, а пока
    /// поднимается другая модель — тем более: движок в приложении один, и вторая смена
    /// выдернула бы его из-под первой. Отказ обязан быть видимым и объяснённым, а не
    /// молчаливым. Оба признака приходят параметрами, а не читаются из `AppState` — иначе
    /// функция перестала бы быть чистой.
    static func makeActiveAvailability(
        isRecording: Bool,
        isPreparingAnotherModel: Bool = false
    ) -> ModelRowActionAvailability {
        if isRecording {
            return .unavailable(
                reason: Localized.text("Kekoso can’t switch models while a recording is in progress.")
            )
        }
        if isPreparingAnotherModel {
            return .unavailable(reason: Localized.text("Kekoso is still getting another model ready."))
        }
        return .available
    }

    // MARK: - Ожидание при переключении (первая подготовка модели)

    /// Заголовок строки ожидания.
    ///
    /// Первая подготовка модели названа первой прямо в тексте: человек, который видит
    /// «Loading the model…» третью минуту, имеет все основания решить, что приложение
    /// зависло, — именно так эта пауза и была принята за краш.
    static func switchingTitle(isFirstPreparation: Bool) -> String {
        isFirstPreparation
            ? Localized.text("Getting this model ready for the first time")
            : Localized.text("Loading the model…")
    }

    /// Объяснение под заголовком — только для первой подготовки: почему это надолго и что
    /// платить придётся один раз. Для второго и последующих переключений объяснять нечего,
    /// они укладываются в секунду, и лишняя строка там была бы шумом.
    static func switchingExplanation(isFirstPreparation: Bool) -> String? {
        guard isFirstPreparation else { return nil }
        return Localized.text("""
            macOS is compiling it for the Neural Engine — this can take a few minutes. \
            It happens once per model; switching to it later takes about a second.
            """)
    }

    /// Часы ожидания: «0:07 elapsed», «2:35 elapsed».
    ///
    /// Единственный доступный признак жизни — CoreML не сообщает ни прогресса, ни оценки
    /// оставшегося времени. Отрицательное значение (часы машины перевели назад посреди
    /// ожидания) показывается как ноль, а не как минус.
    static func elapsedText(_ elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed))
        return Localized.text("\(seconds / 60):\(String(format: "%02d", seconds % 60)) elapsed")
    }

    /// Занятое на диске место человекочитаемо. 483 МБ пользователь имеет право видеть.
    static func sizeText(_ descriptor: ModelDescriptor) -> String {
        ModelDownloadStepLogic.byteText(descriptor.approximateTotalSizeBytes)
    }

    /// Суммарный вес всей библиотеки в шапке раздела (R14, AC13). Та же функция
    /// форматирования, что и вес одной модели в карточке (`sizeText`) — два разных формата
    /// размеров в одном приложении заметил бы пользователь. Пустая библиотека (0 байт)
    /// форматируется тем же путём, а не отдельной строкой-заглушкой: см. `byteText(0)`.
    static func totalSizeText(_ bytes: Int64) -> String {
        ModelDownloadStepLogic.byteText(bytes)
    }

    /// Предупреждение перед удалением модели (R12, AC6).
    ///
    /// Удаление активной модели называет последствие — диктовка остановится, пока не выбрана
    /// другая модель, — и, если после удаления останется хотя бы одна установленная модель
    /// (`ActiveModelLogic.replacement(afterRemoving:installed:)`), сразу предлагает её вместо
    /// абстрактного «скачайте снова»: под рукой уже может быть рабочая альтернатива, и качать
    /// сотни мегабайт второй раз незачем.
    ///
    /// На **активной** модели держится не только диктовка, но и весь раздел Transcribe: с
    /// 2026-08-29 очередь файлов, ссылок и записей созвонов работает на ней же
    /// (`ActiveModelFileTranscriber`). Раньше эта ветка была привязана к Parakeet — очередь умела
    /// только её, — и предупреждение про Parakeet приходилось показывать даже тому, кто ею не
    /// пользовался. Теперь последствие ровно одно и то же для любой активной модели, включая
    /// папку-наблюдателя и пункт Services, работающие без открытого окна.
    static func removalWarning(
        for descriptor: ModelDescriptor,
        isActive: Bool,
        installed: [ModelDescriptor] = []
    ) -> String {
        let replacement = ActiveModelLogic.replacement(afterRemoving: descriptor, installed: installed)

        guard isActive else {
            return Localized.text("“\(descriptor.displayName)” will be removed from this Mac.")
        }

        var warning = Localized.text("""
            Removing “\(descriptor.displayName)” stops dictation from working until you pick \
            another model. Your history and settings stay.
            """)
        // Очередь распознаёт активной моделью, поэтому её удаление уносит и то, что работает
        // без открытого окна, — об этом человек узнал бы иначе только по молчанию.
        warning += " " + Localized.text("""
            Transcribing files and links stops as well — including watched folders \
            and the Services menu item.
            """)
        if replacement == nil {
            return warning
        }
        if let replacement {
            warning += " " + Localized.text("""
                “\(replacement.displayName)” is already installed — make it active to keep dictating.
                """)
        }
        return warning
    }

    /// Есть ли вообще установленная модель.
    static func hasAnyInstalledModel(_ rows: [ModelRow]) -> Bool {
        rows.contains { $0.isInstalled }
    }

    /// Текст при отсутствии установленных моделей.
    static var emptyStateTitle: String { Localized.text("No model installed") }
    static var emptyStateExplanation: String {
        Localized.text("""
            Dictation needs a speech model. Download one to start using Kekoso again — \
            nothing else you set up was lost.
            """)
    }

    /// Тон статуса загрузки — единственное место, которое решает, что идущая загрузка
    /// красится нейтральным второстепенным текстом, а сорвавшаяся — тревогой. Вьюха только
    /// подставляет токен через `KekosoTheme.color(for:)`, поэтому решение проверяется тестом,
    /// а не живёт условием прямо в `.foregroundStyle`.
    static func downloadStatusTone(for state: ModelDownloadState) -> KekosoTheme.SemanticTone {
        switch state {
        case .failed:
            return .danger
        case .idle, .ready, .running:
            return .secondary
        }
    }

    /// Состояние загрузки, которое показывает конкретная строка (Pitfall 5): прогресс и
    /// ошибка держатся по идентификатору модели, а не одним `@State` на весь экран, иначе
    /// загрузка одной модели видна во всех строках, а ошибка модели A всплывает в строке B.
    /// Строки, для которых записи нет — загрузка не начиналась или уже сброшена, — получают
    /// `.idle` и ничего не показывают.
    static func downloadState(
        for identifier: String,
        in states: [String: ModelDownloadState]
    ) -> ModelDownloadState {
        states[identifier] ?? .idle
    }
}
