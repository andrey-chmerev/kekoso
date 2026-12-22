//
//  AppEnvironment+ModelMemory.swift
//  Kekoso
//

import Foundation

/// Память о выборе и подготовке модели — вынесена из `AppEnvironment.swift` отдельным файлом:
/// тот уже собирает весь граф приложения и упирается в предел длины файла, который держит
/// swiftlint (тот же довод, что у `AppEnvironment+Recording`, `AppEnvironment+FolderWatch`,
/// `AppEnvironment+Shortcuts`). Оба метода были `fileprivate` внутри `AppEnvironment.swift` —
/// здесь такая видимость невозможна (доступ ограничен файлом, а не типом), а `switchModel(to:)`
/// и `activateDictation()`, которые их зовут, остаются в главном файле; отсюда обычная,
/// без-`private`, видимость — тот же случай, что `hotkey` и `panel`.
extension AppEnvironment {
    /// Записывает выбор модели в настройки после успешного переключения: и саму активную
    /// модель, и отметку о том, что она уже поднималась.
    ///
    /// `AppPreferences` — структура поверх `UserDefaults`: запись через локальную копию
    /// доходит до общего хранилища, потому что `defaults` — ссылочный тип. Копия нужна лишь
    /// затем, что свойство объявлено `let`.
    func rememberActiveModel(_ model: ModelDescriptor) {
        var current = preferences
        current.activeModelIdentifier = model.identifier
        rememberPreparedModel(model)
    }

    /// Отмечает, что модель успешно поднялась: значит её CoreML-компиляция закэширована
    /// системой, и следующее переключение на неё займёт секунду вместо минут. Раздел Models
    /// library читает это, чтобы предупреждать о долгом ожидании только там, где оно
    /// действительно будет (`AppPreferences.preparedModelIdentifiers`).
    func rememberPreparedModel(_ model: ModelDescriptor) {
        preferences.markModelPrepared(model.identifier)
    }

    /// Поднималась ли эта модель на этой машине раньше — то есть будет ли её подготовка
    /// быстрой. Раздел Models library спрашивает это перед тем, как показать человеку, чего
    /// ждать: первое переключение на модель занимает минуты компиляции под Neural Engine,
    /// каждое следующее — около секунды.
    func hasPreparedModel(_ model: ModelDescriptor) -> Bool {
        preferences.hasPreparedModel(model.identifier)
    }
}
