//
//  CompositeModelStore.swift
//  Kekoso
//

import Foundation

/// Диспетчер `ModelStore` по семействам моделей (R6).
///
/// Пять моделей каталога ставятся тремя принципиально разными установщиками
/// (`ParakeetInstaller`, `FluidRepoInstaller`, `WhisperKitInstaller`, см. `ModelInstalling`) —
/// этот тип выбирает нужный по `ModelDescriptor.family` и остаётся единственным местом, где
/// онбординг и `ModelDownloadStepView` видят контракт `ModelStore`, не зная о делении на
/// семейства вовсе. Сам диспетчер не открывает сеть и не решает, обрывом или блокировкой хоста
/// была ошибка, — эту работу (`ModelDownloadScope.allowingNetwork`, R7, `DownloadErrorClassifier`)
/// целиком держит установщик, которому он передал вызов; диспетчер её не трогает и не может
/// случайно обойти или продублировать (AC2 — движок поднят, `ModelHub.offlineMode == true`,
/// пользователь жмёт Download второй модели, и загрузка идёт своим установщиком как обычно).
nonisolated struct CompositeModelStore: ModelStore {
    private let knownModels: [ModelDescriptor]
    private let parakeetInstaller: ModelInstalling
    private let senseVoiceInstaller: ModelInstalling
    private let whisperInstaller: ModelInstalling

    /// Основной инициализатор — принимает установщики напрямую, чтобы тесты подставляли
    /// шпионов вместо реальных `AsrModels.download`/`ModelHub.download`/`WhisperKit.download`.
    init(
        knownModels: [ModelDescriptor] = ModelCatalogue.all,
        parakeetInstaller: ModelInstalling,
        senseVoiceInstaller: ModelInstalling,
        whisperInstaller: ModelInstalling
    ) {
        self.knownModels = knownModels
        self.parakeetInstaller = parakeetInstaller
        self.senseVoiceInstaller = senseVoiceInstaller
        self.whisperInstaller = whisperInstaller
    }

    /// Удобный дефолт для реальной сборки (`AppEnvironment`) — собирает все три установщика из
    /// одного `ModelStorage`, как раньше делал единственный `FluidAudioModelStore`.
    init(storage: ModelStorage, knownModels: [ModelDescriptor] = ModelCatalogue.all) {
        self.init(
            knownModels: knownModels,
            parakeetInstaller: ParakeetInstaller(storage: storage),
            senseVoiceInstaller: FluidRepoInstaller(storage: storage),
            whisperInstaller: WhisperKitInstaller(storage: storage)
        )
    }

    // MARK: - installedModels

    /// Обходит каталог (`knownModels`, по умолчанию `ModelCatalogue.all`) и оставляет те записи,
    /// чья структурная проверка у СВОЕГО установщика прошла — отдельного обхода файловой системы
    /// диспетчер не ведёт, доверяя это каждому установщику (см. `ModelInstalling.verify`).
    func installedModels() -> [ModelDescriptor] {
        knownModels.filter { model in
            (try? installer(for: model.family).verify(model)) != nil
        }
    }

    // MARK: - download / verify / remove

    func download(_ model: ModelDescriptor, progress: @escaping (DownloadProgress) -> Void) async throws {
        try await installer(for: model.family).install(model, progress: progress)
    }

    func verify(_ model: ModelDescriptor) throws {
        try installer(for: model.family).verify(model)
    }

    func remove(_ model: ModelDescriptor) throws {
        try installer(for: model.family).remove(model)
    }

    // MARK: - Маршрутизация

    /// Установщик для семейства модели. Switch намеренно исчерпывающий, без `default`:
    /// `ModelFamily` — закрытый enum этого модуля, и появление в нём нового семейства должно
    /// провалить сборку здесь же, а не молча остаться без установщика.
    private func installer(for family: ModelFamily) -> ModelInstalling {
        switch family {
        case .parakeet:
            return parakeetInstaller
        case .senseVoice:
            return senseVoiceInstaller
        case .whisper:
            return whisperInstaller
        }
    }
}
