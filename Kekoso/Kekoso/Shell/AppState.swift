//
//  AppState.swift
//  Kekoso
//

import Combine
import Foundation

/// Состояние конвейера диктовки. Ошибка не является отдельным состоянием — она живёт
/// в `AppState.lastError` и не блокирует переход обратно в `.idle`.
enum RecordingState: Equatable {
    /// Микрофон не слушает, ничего не происходит.
    case idle

    /// Идёт захват речи с микрофона.
    case recording

    /// Запись остановлена, идёт распознавание/постобработка захваченного аудио.
    case processing
}

/// Идентификаторы окон приложения, которыми управляет `AppState`. Совпадают со значениями
/// `id`, переданными в `Window(id:)` в `KekosoApp` — единственное место, где эти строки
/// используются как идентификаторы сцен.
enum AppWindow: String, CaseIterable {
    /// Главное окно приложения (открывается после онбординга или из меню-бара).
    case main

    /// Окно семишагового онбординга при первом запуске.
    case onboarding
}

/// Центральное состояние оболочки приложения — то, что читает `MenuBarExtra` и окна.
///
/// Держится в `ObservableObject`, а не в `@State` вьюхи: `MenuBarExtra` — известный случай,
/// когда SwiftUI не перерисовывает `content`-замыкание при изменении `@State`, объявленного
/// внутри него самого. Источник истины должен жить снаружи и наблюдаться через
/// `@StateObject`/`@EnvironmentObject`, чтобы обновления доходили до иконки меню-бара.
///
/// Не отвечает за побочные эффекты AppKit (`NSApplication.setActivationPolicy` и т.п.) —
/// это состояние, а не оркестрация. Переключение `.regular`/`.accessory` при открытии
/// и закрытии окон делает `KekosoApp`, читая `hasOpenWindow`.
@MainActor
final class AppState: ObservableObject {
    /// Текущее состояние конвейера диктовки.
    @Published var recordingState: RecordingState = .idle

    /// Текущий уровень входного сигнала микрофона для отрисовки волны, диапазон 0...1.
    @Published var signalLevel: Double = 0

    /// Последняя ошибка для показа пользователю. `nil`, если ошибок нет или пользователь
    /// уже её увидел и она была сброшена явно.
    @Published var lastError: String?

    /// Набор сейчас открытых окон приложения.
    @Published private(set) var openWindows: Set<AppWindow> = []

    /// Есть ли хоть одно открытое окно — по этому флагу `KekosoApp` решает, переключать ли
    /// `ActivationPolicy` в `.regular` (иначе окно не получит фокус и не попадёт в Dock).
    var hasOpenWindow: Bool {
        !openWindows.isEmpty
    }

    /// Отмечает окно как открытое. Вызывается из `.onAppear` содержимого окна.
    func windowOpened(_ window: AppWindow) {
        openWindows.insert(window)
    }

    /// Отмечает окно как закрытое. Вызывается из `.onDisappear` содержимого окна.
    func windowClosed(_ window: AppWindow) {
        openWindows.remove(window)
    }
}
