//
//  AppEnvironment+Recording.swift
//  Kekoso
//

import Foundation

/// Управление идущей записью снаружи панели (R10).
///
/// Отдельным файлом, а не строкой в `AppEnvironment.swift`: тот уже собирает весь граф
/// приложения и упирается в предел длины файла, который держит swiftlint. Дробление по темам —
/// тот же приём, что `AppEnvironment+FolderWatch` и `AppEnvironment+Shortcuts`.
extension AppEnvironment {
    /// Переключает запись созвона — то же действие, что у назначенного сочетания (R1).
    ///
    /// Открыто наружу ради пункта меню-бара: в видах окна `mini` и `none` кнопок на экране нет,
    /// и меню остаётся единственным способом остановить запись мышью — тем же доводом, что и у
    /// остановки диктовки ниже.
    func toggleCallRecording() {
        callRecording?.toggle()
    }

    /// Останавливает идущую запись так же, как отпускание хоткея: с распознаванием и вставкой,
    /// а не отменой (R10, AC13).
    ///
    /// Открыто наружу ради пункта `Stop Recording` в меню-баре — единственного способа
    /// остановить запись мышью в видах `mini` и `none`, где панели с кнопками нет.
    ///
    /// Второй проверки «а идёт ли запись» здесь намеренно нет, хотя пункт меню и так
    /// неактивен вне записи (`MenuBarIconLogic.isStopEnabled`): единственный, кто знает про
    /// живую сессию, — сам координатор (`guard let session = activeSession` в
    /// `finishRecording()`), и держать снаружи второе мнение об этом значило бы завести
    /// источник истины, который однажды разойдётся с настоящим. Не поднятый конвейер
    /// деградирует молча по тому же правилу мягкого отсутствия, что и остальные подсистемы.
    func stopRecording() async {
        await coordinator?.finishRecording()
    }

    /// Подключает кнопки `Stop` и `Cancel` классической панели к конвейеру (R11, AC15).
    ///
    /// До этого метода их замыкания были объявлены в `RecordingPanelModel` и вызывались из
    /// вёрстки, но не присваивались нигде в проекте — обе кнопки на экране не делали ничего.
    /// Ссылка на координатор слабая: панель живёт всё время работы приложения, а конвейер
    /// пересобирается при смене модели, и сильная ссылка держала бы выгруженный.
    func bindPanelControls(to coordinator: DictationCoordinator) {
        panel.model.dictationAction = { [weak coordinator] in coordinator?.sessionAction }
        panel.model.onStop = { [weak coordinator] in
            Task { @MainActor in await coordinator?.finishRecording() }
        }
        panel.model.onCancel = { [weak coordinator] in
            coordinator?.cancelRecording()
        }
    }
}
