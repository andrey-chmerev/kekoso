//
//  ModelInstalling.swift
//  Kekoso
//

import Foundation

/// Установщик одного семейства моделей.
///
/// Три семейства каталога ставятся принципиально разными вызовами: Parakeet — через
/// `AsrModels.download`, репозитории FluidInference (SenseVoice) — через `ModelHub.download`,
/// Whisper — через `WhisperKit.download` плюс отдельная загрузка токенайзера. Раньше всё это
/// пришлось бы уместить в один `ModelStore` с ветвлением внутри каждого метода; вместо этого
/// семейство выбирает **реализацию**, а диспетчер (`CompositeModelStore`) остаётся тонким и
/// сохраняет неизменным контракт `ModelStore` для онбординга и раздела Models library (R6).
///
/// Протокол намеренно уже `ModelStore`: у установщика нет `installedModels()` — «какие модели
/// установлены» знает диспетчер, обходя каталог, а не каждое семейство по отдельности.
nonisolated protocol ModelInstalling: Sendable {
    /// Ставит модель, докладывая о прогрессе. Сеть открывается только на время этого вызова
    /// (`ModelDownloadScope.allowingNetwork`, R7) — вне установки приложение молчит (R13).
    func install(_ model: ModelDescriptor, progress: @escaping (DownloadProgress) -> Void) async throws

    /// Структурная проверка «модель на месте и её можно поднимать». Бросает, если чего-то не
    /// хватает: узнать об этом сразу после загрузки дешевле, чем на первой диктовке.
    func verify(_ model: ModelDescriptor) throws

    /// Удаляет модель с диска. Идемпотентен: удаление отсутствующей модели — не ошибка.
    func remove(_ model: ModelDescriptor) throws
}

/// Ошибки самого механизма установки — в отличие от `ModelStoreError`, который описывает
/// исходы загрузки (обрыв, блокировка, нехватка места) и показывается пользователю.
enum ModelInstallingError: Error, Equatable {
    /// Установщику передали модель чужого семейства. Это дефект маршрутизации в диспетчере,
    /// а не ситуация пользователя — но падать с попыткой скачать Whisper загрузчиком Parakeet
    /// хуже, чем сказать об этом прямо.
    case unsupportedFamily(modelIdentifier: String)
}
