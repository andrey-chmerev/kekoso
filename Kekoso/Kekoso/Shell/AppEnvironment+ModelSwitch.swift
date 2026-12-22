//
//  AppEnvironment+ModelSwitch.swift
//  Kekoso
//

import Foundation
import os

/// Смена активной модели распознавания.
///
/// Вынесено из `AppEnvironment` по той же причине, что история, словарь и устройства ввода:
/// точка сборки обязана читаться списком зависимостей, а не разрастаться логикой подсистем.
/// Поводом стал раздел MCP — его свойства подняли файл выше лимита, и правильный ответ
/// на это не «поднять лимит», а вернуть точке сборки её роль.
@MainActor
extension AppEnvironment {
    /// Переключает активную модель распознавания без перезапуска приложения (R9-R12, AC4-AC6).
    ///
    /// Порядок ниже критичен и закреплён тестом (`AppEnvironmentTests`): отказ во время записи
    /// → `unload()` прежнего движка → `prepare()` нового → и только после успеха — подмена
    /// движка в координаторе и запись идентификатора в `AppPreferences`. Провал `prepare()` не
    /// трогает сохранённый идентификатор — прежний выбор остаётся действующим для следующего
    /// запуска, даже если сам движок к этому моменту уже выгружен и работать сейчас нечем
    /// (осознанный компромисс в пользу памяти, Plan Risk 2: держать одновременно два движка
    /// означало бы пик потребления до ~1.5 ГБ вместо выгрузки одного перед подъёмом другого).
    ///
    /// Идёт **своим** путём пересборки координатора (`startCoordinator(engine:)`), а не через
    /// `activateDictation()`: та сохраняет `guard coordinator == nil` ради идемпотентности
    /// повторного вызова, и ослаблять этот guard ради второго случая — то самое смешение двух
    /// разных путей (Pitfall 6), которого план требует избегать.
    func switchModel(to model: ModelDescriptor) async -> ModelSwitchOutcome {
        guard appState.recordingState == .idle else {
            return .recordingInProgress(
                reason: Localized.text("Kekoso can’t switch models while a recording is in progress.")
            )
        }

        // Очередь файлов — второй потребитель движка, появившийся вместе с разделом Transcribe.
        // Резерв `beginEngineSwap()` ниже прикрывает только диктовку: он ничего не знает о
        // задаче, которая прямо сейчас распознаёт файл. Без этой проверки смена модели
        // выдёргивала бы движок из-под работающей задачи, и та падала бы невнятным
        // `prepareFailed` — при том что человек всего лишь выбрал другую модель.
        if transcriptionQueue?.hasJobInProgress == true {
            return .queueBusy(
                reason: Localized.text("Kekoso can’t switch models while files or links are being transcribed.")
            )
        }

        guard let storage else {
            return .prepareFailed(reason: Localized.text("Model storage is unavailable."))
        }

        // Резерв берётся ДО выгрузки прежнего движка и держится до конца смены. Проверки
        // `recordingState` выше недостаточно: ниже стоят две точки приостановки — `unload()` и
        // `prepare()` (последняя занимает секунды на компиляции CoreML), и в этот зазор человек
        // успевает нажать хоткей. Без резерва запись пошла бы на уже выгруженном движке, и её
        // текст потерялся бы на распознавании — то есть ровно то, чего приложение диктовки
        // допускать не имеет права.
        if let coordinator, coordinator.beginEngineSwap() == false {
            return .recordingInProgress(
                reason: Localized.text("Kekoso can’t switch models while a recording is in progress.")
            )
        }

        await unloadCurrentEngine()

        let newEngine = engineFactory(model, storage)
        do {
            try await newEngine.prepare()
        } catch {
            logger.error(
                "ASR engine failed to prepare during model switch: \(String(describing: error), privacy: .public)"
            )
            // Прежний движок уже выгружен — это осознанная цена порядка «сначала освободить
            // память» (Plan Risk 2). Резерв снимаем, движок не подменяем: конвейер остаётся с
            // прежним, неготовым, и `beginRecording()` откажет по `isReady` до записи, а не
            // после неё.
            coordinator?.endEngineSwap(installing: nil)
            return .prepareFailed(reason: Localized.text("Kekoso could not load \(model.displayName)."))
        }

        installEngine(newEngine)

        rememberActiveModel(model)

        // Конвейер не пересобирается: меняется ровно один его сотрудник. Пересборка
        // перезапускала бы перехват клавиатуры и сбрасывала бы состояние сессии — побочное
        // движение, которого выбор модели не требует (см. `DictationCoordinator.endEngineSwap`).
        if let coordinator {
            coordinator.endEngineSwap(installing: newEngine)
        } else if let newCoordinator = startCoordinator(engine: newEngine) {
            // Конвейера ещё не было: модель ставят до первой диктовки, и переключение — это
            // первый момент, когда его вообще можно поднять.
            installCoordinator(newCoordinator)
        }

        return .switched
    }

    /// Язык, назначенный **активной** модели (`Auto` — `nil`) — подсказка диктовки.
    ///
    /// Резолвится на каждый вызов, а не запоминается: и активная модель, и её язык меняются,
    /// пока приложение работает, — а вызывается это раз на запись, уже после того, как человек
    /// отпустил хоткей. Резолвер тот же, что у конвейера (`ActiveModelLogic.resolve`), поэтому
    /// подсказка не может уехать к модели, которой сейчас не распознают.
    func activeModelLanguage() -> ASRLanguage? {
        guard let modelStore else { return nil }
        guard let active = ActiveModelLogic.resolve(
            stored: preferences.activeModelIdentifier,
            installed: modelStore.installedModels()
        ) else { return nil }
        return preferences.language(forModel: active.identifier)
    }

    /// Отдаёт очереди то, что до неё не доходило: цепочку постобработки и язык модели.
    ///
    /// Обе настройки человек задаёт один раз и ждёт их везде, где Kekoso превращает звук в
    /// текст. Со словарём это уже было починено (иначе `transcribe_file`/`transcribe_url` и
    /// раздел Transcribe отдавали сырой вывод движка вопреки описанию `vocabulary_list`), с
    /// языком — нет: файл, ссылка и запись созвона уходили в очередь без языка, то есть в auto,
    /// хотя подпись в настройках обещает «Recognition languages are chosen per model».
    ///
    /// Замыканием, а не значением: и модель, и её язык человек меняет, пока приложение
    /// работает, — снимок, взятый один раз при запуске, устарел бы к первому же файлу,
    /// поставленному после этой смены.
    func shareDictationSettingsWithQueue() {
        transcriptionQueue?.postProcessor = makeTextPostProcessor()
        transcriptionQueue?.defaultLanguage = { [weak self] in self?.activeModelLanguage() }
    }

    /// Собирает и запускает координатор диктовки на переданном движке — общая часть
    /// `activateDictation()` и `switchModel(to:)`. `nil`, если история недоступна или хоткей
    /// не смог подписаться (нет Accessibility) — в обоих случаях причина уже залогирована
    /// (и в случае хоткея показана через `appState.lastError`), вызывающей стороне
    /// останется лишь не подменять `coordinator`.
    func startCoordinator(engine: ASREngine) -> DictationCoordinator? {
        guard let history else {
            logger.error("dictation cannot (re)start: history is unavailable")
            return nil
        }

        let newCoordinator = DictationCoordinator(
            hotkey: hotkey,
            capture: capture,
            engine: engine,
            delivery: delivery,
            postProcessor: makeTextPostProcessor(),
            history: history,
            panel: panel,
            appState: appState,
            sounds: sounds,
            languageHint: { [weak self] in self?.activeModelLanguage() },
            notify: { [weak self] message in self?.appState.lastError = message },
            translator: translation.translator,
            translationReadiness: { [weak self] in self?.translationReadiness() ?? .notConfigured },
            announce: { [weak self] in self?.recordingNotices?.deliver($0) }
        )

        newCoordinator.makeRewriteSession = { [weak self] action, bundleID in
            guard let self, !Self.isSyntheticRun,
                  let mode = self.dictationModes.resolve(action: action, bundleID: bundleID) else { return nil }
            return RewriteSession(mode: mode, rewriter: self.dictationRewriter)
        }
        bindPanelControls(to: newCoordinator)

        do {
            try newCoordinator.start()
        } catch {
            logger.error("hotkey monitor failed to start: \(String(describing: error), privacy: .public)")
            appState.lastError = Localized.text("""
                Kekoso can’t listen for your shortcut without Accessibility access.
                """)
            return nil
        }

        return newCoordinator
    }
}
