//
//  ModelsLibraryView.swift
//  Kekoso
//

import SwiftUI

/// Раздел Models library.
struct ModelsLibraryView: View {
    /// Хранилище моделей. Инжектируется, чтобы превью не лезло в сеть и на диск.
    let store: ModelStore?

    /// Чтение сохранённого идентификатора активной модели. Инжектируется закрытием, а не
    /// прямым `AppPreferences()` внутри `reload()` (по образцу `HomeView.load`), чтобы превью
    /// и тесты не читали настоящий `UserDefaults.standard`.
    let activeModelIdentifierProvider: () -> String?

    /// Переключение активной модели — **настоящее**, с подъёмом движка:
    /// `AppEnvironment.switchModel(to:)`. Инжектируется закрытием по образцу `selectDevice`,
    /// чтобы превью и тесты не поднимали CoreML.
    ///
    /// Раньше здесь стояла прямая запись идентификатора в `AppPreferences`, и это была ложь
    /// интерфейсу: бейдж «active» переезжал, действия строки менялись, а конвейер продолжал
    /// диктовать прежней моделью до перезапуска приложения (R10 не выполнялся). Хуже того,
    /// `prepare()` новой модели не вызывался никогда — побитые веса или отсутствующий
    /// токенайзер не давали о себе знать вовсе.
    /// `@MainActor` в типе обязателен: без него замыкание приводится к `nonisolated`-типу и
    /// смена модели исполняется вне главного актора (см. `MainWindowView.switchModel`).
    let switchModel: @MainActor (ModelDescriptor) async -> ModelSwitchOutcome

    /// Идёт ли сейчас запись. Нужен, чтобы «Make active» была видимо недоступна **до** клика с
    /// объяснением причины (AC5), а не отвечала отказом после него.
    let isRecording: () -> Bool

    /// Поднималась ли модель на этой машине раньше (`AppEnvironment.hasPreparedModel(_:)`).
    /// Инжектируется закрытием по образцу `activeModelIdentifierProvider`.
    ///
    /// От ответа зависит, что человек прочтёт, нажав «Make active»: первая подготовка модели —
    /// это минуты компиляции CoreML под Neural Engine (Whisper large-v3-turbo — 2 мин 35 с,
    /// SenseVoiceSmall — около десяти минут на M4 Max), любая следующая — около секунды.
    /// Раньше и там и там висела одна строка «Loading the model…», и трёхминутное молчание
    /// читалось как зависшее приложение.
    let hasPreparedModel: (ModelDescriptor) -> Bool

    /// Фактически занятый на диске объём всей библиотеки (R14, AC13). Инжектируется закрытием
    /// по тому же образцу, что и `activeModelIdentifierProvider`: `store` знает только про
    /// `ModelStore` (установку/удаление/проверку конкретных моделей), а подсчёт объёма каталога
    /// целиком живёт в `ModelStorage` — другом типе с другой ответственностью. Превью и тесты
    /// подменяют это закрытие, не трогая настоящий `~/Library/Application Support`.
    let librarySizeProvider: () -> Int64

    /// Язык, назначенный модели человеком (`AppPreferences.language(forModel:)`), и запись
    /// нового выбора. Двумя закрытиями, а не прямым обращением к `AppPreferences` внутри вью, —
    /// по тому же образцу, что и `activeModelIdentifierProvider` выше: превью и тесты не
    /// должны читать и писать настоящий `UserDefaults.standard`.
    let languageProvider: (ModelDescriptor) -> ASRLanguage?
    let setLanguage: (ModelDescriptor, ASRLanguage?) -> Void

    @State private var rows: [ModelRow] = []
    // Состояние загрузки по идентификатору модели, а не одно на весь экран (Pitfall 5):
    // иначе прогресс и ошибка одной строки просачиваются во все остальные.
    @State private var downloadStates: [String: ModelDownloadState] = [:]
    // Состояние переключения активной модели — по идентификатору, тем же приёмом, что и
    // состояние загрузки: подъём движка занимает секунды, и человек должен видеть, что
    // происходит именно с той строкой, на которой он нажал.
    @State private var switchStates: [String: ModelSwitchUIState] = [:]
    @State private var pendingRemoval: ModelDescriptor?
    @State private var totalSizeBytes: Int64 = 0
    // Отсутствие записи — `Auto`: то же представление, что и в настройках, второго значения
    // для «язык не выбран» здесь не заводится. Не `private`: строку языка рисует расширение
    // в `ModelsLibraryCardViews.swift` (тот же приём, что у `TranscribeView.transcriptStore`).
    @State var selectedLanguages: [String: ASRLanguage] = [:]

    init(
        store: ModelStore? = nil,
        activeModelIdentifierProvider: @escaping () -> String? = { AppPreferences().activeModelIdentifier },
        switchModel: @escaping @MainActor (ModelDescriptor) async -> ModelSwitchOutcome = { _ in
            .prepareFailed(reason: Localized.text("Model switching is unavailable."))
        },
        isRecording: @escaping () -> Bool = { false },
        hasPreparedModel: @escaping (ModelDescriptor) -> Bool = { _ in true },
        librarySizeProvider: @escaping () -> Int64 = {
            guard let storage = try? ModelStorage() else { return 0 }
            return (try? storage.installedLibrarySizeBytes()) ?? 0
        },
        languageProvider: @escaping (ModelDescriptor) -> ASRLanguage? = {
            AppPreferences().language(forModel: $0.identifier)
        },
        setLanguage: @escaping (ModelDescriptor, ASRLanguage?) -> Void = {
            AppPreferences().setLanguage($1, forModel: $0.identifier)
        }
    ) {
        self.store = store
        self.activeModelIdentifierProvider = activeModelIdentifierProvider
        self.switchModel = switchModel
        self.isRecording = isRecording
        self.hasPreparedModel = hasPreparedModel
        self.librarySizeProvider = librarySizeProvider
        self.languageProvider = languageProvider
        self.setLanguage = setLanguage
        // Библиотека читается здесь, а не в `.task`: тот выполняется после первого кадра, и
        // раздел успевал мигнуть предложением поставить первую модель («библиотека пуста»,
        // «0 bytes used») человеку, у которого моделей полтора гигабайта. Обход каталога —
        // единицы миллисекунд, ложный кадр стоит дороже.
        let installed = store?.installedModels() ?? []
        _rows = State(initialValue: ModelsLibraryLogic.rows(
            installed: installed,
            activeModelIdentifier: activeModelIdentifierProvider()
        ))
        _totalSizeBytes = State(initialValue: librarySizeProvider())
        // Выбор языка читается один раз при сборке и дальше живёт в состоянии вью: пикер
        // обязан перерисоваться сразу после выбора, а `AppPreferences` — не источник
        // изменений для SwiftUI, обратного сигнала из `UserDefaults` вью не получает.
        _selectedLanguages = State(initialValue: Dictionary(
            uniqueKeysWithValues: ModelCatalogue.all.compactMap { descriptor in
                languageProvider(descriptor).map { (descriptor.identifier, $0) }
            }
        ))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Models library")
                    .font(.largeTitle.weight(.semibold))

                // Суммарный вес всей библиотеки (R14, AC13) — не вес одной модели, а фактически
                // занятый на диске объём каталога `Models.noindex` целиком.
                Text("\(ModelsLibraryLogic.totalSizeText(totalSizeBytes)) used on this Mac")
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.textSecondary)

                if !ModelsLibraryLogic.hasAnyInstalledModel(rows) {
                    emptyNotice
                }

                ForEach(rows) { row in
                    modelCard(row)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert(
            "Remove this model?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval
        ) { descriptor in
            Button("Remove", role: .destructive) { remove(descriptor) }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: { descriptor in
            Text(ModelsLibraryLogic.removalWarning(
                for: descriptor,
                isActive: rows.first { $0.descriptor.identifier == descriptor.identifier }?.isActive ?? false,
                installed: rows.filter { $0.isInstalled }.map(\.descriptor)
            ))
        }
    }

    private var emptyNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ModelsLibraryLogic.emptyStateTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.warning)
            Text(ModelsLibraryLogic.emptyStateExplanation)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    /// Карточка модели (R3): логотип вендора, имя, бейдж «active», вес, число языков, шкалы
    /// качества и скорости, лицензия, предупреждение `caution` (у Whisper — видно ещё до
    /// установки, R17), кнопки действий и статус текущей загрузки.
    private func modelCard(_ row: ModelRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                vendorLogo(row.descriptor.vendor)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(row.descriptor.displayName)
                            .font(.system(size: 13, weight: .semibold))
                        if row.isActive {
                            // Зелёная точка рядом со словом — привычный знак работающего
                            // состояния: взгляд находит её раньше, чем успевает прочесть
                            // текст, а человек открывает раздел именно за ответом «какая
                            // модель сейчас работает».
                            KekosoActiveBadge(title: "active")
                                .accessibilityLabel("Active model")
                        }
                    }
                    Text("\(ModelsLibraryLogic.sizeText(row.descriptor)) · "
                        + "\(ModelsLibraryLogic.languageText(row.descriptor))")
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.textSecondary)
                }

                Spacer()

                actionButtons(for: row)
            }

            ModelScoreBar(
                label: "Quality",
                score: ModelScoreLogic.qualityScore(for: row.descriptor.quality),
                text: ModelScoreLogic.qualityText(row.descriptor.quality)
            )
            ModelScoreBar(
                label: "Speed",
                score: ModelScoreLogic.speedScore(for: row.descriptor.speed),
                text: ModelScoreLogic.speedText(row.descriptor.speed)
            )

            if ModelsLibraryLogic.isLanguageSelectable(row.descriptor) {
                languageRow(row.descriptor)
            }

            Link(row.descriptor.license.name, destination: row.descriptor.license.url)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.blue)

            // Предупреждение о додумывании текста показывается независимо от того, стоит ли
            // модель уже на диске (R17) — человек должен прочесть его до того, как нажмёт
            // Download, а не после.
            if let caution = row.descriptor.caution {
                cautionNotice(caution)
            }

            downloadStatus(for: row.descriptor)
            switchStatus(for: row.descriptor)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    private func cautionNotice(_ text: String) -> some View {
        Label {
            Text(text)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .foregroundStyle(KekosoTheme.warning)
    }

    @ViewBuilder
    private func actionButtons(for row: ModelRow) -> some View {
        HStack(spacing: 8) {
            ForEach(ModelsLibraryLogic.actions(for: row), id: \.self) { action in
                actionButton(action, for: row)
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: ModelRowAction, for row: ModelRow) -> some View {
        switch action {
        case .download:
            // `GhostButtonStyle`, а не `PrimaryActionButtonStyle`: та растягивается на всю
            // ширину (`frame(maxWidth: .infinity)`), а здесь кнопка живёт в узкой строке рядом
            // с текстом, а не занимает всю карточку. `.prominent` — это основное действие в
            // пустой строке (модель ещё не скачана).
            Button("Download") { Task { await download(row.descriptor) } }
                .buttonStyle(GhostButtonStyle(emphasis: .prominent))
                .controlSize(.small)
        case .makeActive:
            // Пока одна модель поднимается, вторую начинать нельзя — движок в приложении один,
            // и вторая смена выдернула бы его из-под первой. Строка, которая сейчас грузится,
            // и все остальные гасятся одинаково, но с разными объяснениями.
            let availability = ModelsLibraryLogic.makeActiveAvailability(
                isRecording: isRecording(),
                isPreparingAnotherModel: isPreparingAnyModel
            )
            Button("Make active") { Task { await makeActive(row.descriptor) } }
                .controlSize(.small)
                .disabled(availability != .available)
                .help(availability.unavailabilityReason ?? "")
        case .remove:
            // Удалять файлы модели, которую прямо сейчас читает CoreML, — верный способ
            // получить невнятный отказ вместо понятного отказа.
            Button("Remove", role: .destructive) { pendingRemoval = row.descriptor }
                .controlSize(.small)
                .disabled(isPreparingAnyModel)
        }
    }

    /// Идёт ли подготовка хоть какой-нибудь модели прямо сейчас.
    private var isPreparingAnyModel: Bool {
        switchStates.values.contains { state in
            if case .switching = state { return true }
            return false
        }
    }

    /// Строка состояния переключения — рядом с состоянием загрузки и в том же месте карточки:
    /// человек смотрит туда, где нажимал.
    @ViewBuilder
    private func switchStatus(for descriptor: ModelDescriptor) -> some View {
        switch switchStates[descriptor.identifier] {
        case .none:
            EmptyView()
        case .switching(let startedAt, let isFirstPreparation):
            ModelPreparationNotice(startedAt: startedAt, isFirstPreparation: isFirstPreparation)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(KekosoTheme.color(for: .danger))
        }
    }

    @ViewBuilder
    private func downloadStatus(for descriptor: ModelDescriptor) -> some View {
        let state = ModelsLibraryLogic.downloadState(for: descriptor.identifier, in: downloadStates)
        switch state {
        case .idle, .ready:
            EmptyView()
        case .running(let phase, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                // Тот же индикатор, что в онбординге: скачивание одной модели должно выглядеть
                // одинаково, где бы человек его ни начал. `ProgressView` даёт VoiceOver
                // семантику бесплатно, эта вью — нет, поэтому описываем её вручную:
                // роль прогресса, что грузится и сколько процентов готово.
                GradientProgressBar(value: fraction)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Downloading model")
                    .accessibilityValue("\(Int(fraction * 100)) percent")
                    .accessibilityAddTraits(.updatesFrequently)
                Text(ModelDownloadStepLogic.phaseText(phase))
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.color(for: ModelsLibraryLogic.downloadStatusTone(for: state)))
            }
        case .failed(let message, let canRetry):
            VStack(alignment: .leading, spacing: 8) {
                // `danger`, а не `warning`: это не «модели нет» (можно скачать спокойно), а
                // сорвавшаяся попытка — более срочное состояние.
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.color(for: ModelsLibraryLogic.downloadStatusTone(for: state)))
                    .fixedSize(horizontal: false, vertical: true)
                if canRetry {
                    // Перезапускается модель именно этой строки, а не `ModelCatalogue.defaultModel`
                    // (Pitfall 5) — иначе Retry в строке B тихо перезагружает совсем другую модель.
                    Button("Retry") { Task { await download(descriptor) } }
                        .controlSize(.small)
                }
            }
        }
    }

    private func reload() {
        let installed = store?.installedModels() ?? []
        // Активная модель — та, которой в самом деле распознаёт конвейер, а не
        // `ModelCatalogue.defaultModel` (та лишь предложена онбордингом): разрешается тем же
        // `ActiveModelLogic.resolve(stored:installed:)`, что и `AppEnvironment.activateDictation()`,
        // из идентификатора в `AppPreferences` (AC4 — выбор переживает перезапуск).
        rows = ModelsLibraryLogic.rows(installed: installed, activeModelIdentifier: activeModelIdentifierProvider())
        totalSizeBytes = librarySizeProvider()
    }

    /// Загрузка переиспользует тот же перевод фаз и ошибок, что и экран онбординга: два
    /// разных текста для одной и той же неполадки — это два разных продукта в глазах
    /// пользователя.
    private func download(_ descriptor: ModelDescriptor) async {
        guard let store else { return }
        // Снимок ДО загрузки: после неё библиотека уже не пуста, а решение «поднимать ли
        // конвейер» зависит от того, была ли она пустой (см. ниже).
        let libraryWasEmpty = store.installedModels().isEmpty
        downloadStates[descriptor.identifier] = .running(phase: .listing, fraction: 0)

        do {
            try await store.download(descriptor) { progress in
                Task { @MainActor in
                    downloadStates[descriptor.identifier] = .running(
                        phase: progress.phase,
                        fraction: progress.fractionCompleted
                    )
                }
            }
            try store.verify(descriptor)
            downloadStates[descriptor.identifier] = .ready
            // Первая модель в пустой библиотеке становится активной сама (`ActiveModelLogic.resolve`),
            // но конвейер при запуске без единой модели не поднимался — и кнопки «Make active»
            // у уже активной строки нет, так что до перезапуска хоткей был бы мёртв. Поднимаем
            // его тем же путём, что и смена модели: `switchModel` умеет стартовать с нуля.
            if ModelsLibraryLogic.startsPipeline(afterInstallInto: libraryWasEmpty) {
                await makeActive(descriptor)
                return
            }
        } catch let error as ModelStoreError {
            let failure = ModelDownloadStepLogic.failure(for: error)
            downloadStates[descriptor.identifier] = .failed(message: failure.message, canRetry: failure.canRetry)
        } catch {
            let failure = ModelDownloadStepLogic.failure(for: DownloadErrorClassifier.classify(error))
            downloadStates[descriptor.identifier] = .failed(message: failure.message, canRetry: failure.canRetry)
        }
        reload()
    }

    private func remove(_ descriptor: ModelDescriptor) {
        pendingRemoval = nil
        try? store?.remove(descriptor)
        downloadStates[descriptor.identifier] = .idle
        reload()
    }

    /// Переключение активной модели. Бейдж переезжает только после того, как движок реально
    /// поднялся: `switchModel(to:)` пишет идентификатор в настройки сама, и только после
    /// успешного `prepare()`. Отказ и ошибка показываются в той же строке, что и ошибки
    /// загрузки, — человек смотрит туда же, где нажимал.
    private func makeActive(_ descriptor: ModelDescriptor) async {
        // Первая подготовка модели отличается от последующих на порядки (минуты против
        // секунды), и спросить об этом нужно ДО начала: после успешного `prepare()` модель
        // уже отмечена как подготовленная, и признак был бы потерян.
        switchStates[descriptor.identifier] = .switching(
            startedAt: Date(),
            isFirstPreparation: !hasPreparedModel(descriptor)
        )

        switch await switchModel(descriptor) {
        case .switched:
            switchStates[descriptor.identifier] = nil
        case .recordingInProgress(let reason), .queueBusy(let reason), .prepareFailed(let reason):
            switchStates[descriptor.identifier] = .failed(message: reason)
        }

        reload()
    }
}
