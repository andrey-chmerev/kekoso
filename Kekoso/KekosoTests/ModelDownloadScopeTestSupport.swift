//
//  ModelDownloadScopeTestSupport.swift
//  KekosoTests
//

import Foundation
import Testing

/// Сериализует доступ тестов к процессному состоянию `ModelHub.offlineMode` (FluidAudio),
/// которым управляет `ModelDownloadScope`.
///
/// **Почему это вообще нужно.** Флаг — не тестовая фикстура, а глобальная переменная одного
/// процесса, общая на весь тестовый прогон. Swift Testing по умолчанию выполняет тесты
/// параллельно (в том числе тесты из разных `@Suite`), поэтому пока один сьют держит окно
/// сети открытым через `ModelDownloadScope.allowingNetwork`, счётчик вложенности ненулевой и
/// флаг снят — а другой сьют в этот же момент утверждает, что после его собственного блока
/// флаг вернулся в офлайн-режим, или зовёт `resetForTesting()`, безусловно обнуляя чужой
/// открытый счётчик. Результат — флейк, воспроизводимый только в полном прогоне и
/// отсутствующий при изолированном запуске одного сьюта: ровно так и был найден этот дефект.
///
/// Трогают этот флаг четыре сьюта в четырёх разных файлах — `ModelDownloadScopeTests`,
/// `ASREngineTests` (конструктор `FluidAudioASREngine.init` зовёт `enableOfflineMode()`),
/// `MCPLibraryToolsTests` (`model_install` качает модель внутри `allowingNetwork`) и
/// `ModelStoreTests`/`CompositeModelStoreTests` (по историческому прецеденту в doc-комментарии
/// `downloadPropagatesInstallerErrorUnchanged` — раньше там стоял настоящий `ParakeetInstaller`,
/// и следующая правка вполне может вернуть его). Объединить их в одну сьют-иерархию с
/// `.serialized`, ничего не поломав в структуре четырёх независимых файлов, нельзя — трейт
/// `.serialized` сериализует только тесты внутри одной иерархии `@Suite`. Поэтому вместо этого
/// заведён общий тестовый замок: каждая критическая секция, трогающая флаг, оборачивается в
/// `GlobalOfflineModeGate.shared.withExclusiveAccess`, и все четыре сьюта делят один и тот же
/// экземпляр — эксклюзивность становится сквозной для всего прогона, а не только внутри файла.
///
/// **Почему актор, а не `NSLock`.** Критическая секция в этих тестах — `async`-тело
/// (`allowingNetwork` внутри само приостанавливается на `await`). `NSLock`, взятый в
/// async-функции, не переживает точку приостановки корректно: поток, вызвавший `lock()`, не
/// обязан быть тем же потоком, что дойдёт до `unlock()`, а это неопределённое поведение для
/// не-рекурсивного замка (см. анти-паттерн проекта — по той же причине `ModelDownloadScope`
/// выносит собственные критические секции в отдельные синхронные функции). Актор снимает
/// проблему целиком: очередь ожидающих реализована на `CheckedContinuation`, и ни один вызов
/// не держит поток заблокированным поперёк `await`.
actor GlobalOfflineModeGate {
    /// Один на весь тестовый процесс — гарантия, что все четыре сьюта действительно делят
    /// одну и ту же очередь, а не сериализуются каждый сам по себе.
    static let shared = GlobalOfflineModeGate()

    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private init() {}

    /// Выполняет `body` монопольно относительно всех остальных вызовов этой функции на
    /// `shared` — в том числе из других сьютов, выполняющихся в этот момент параллельно.
    /// `rethrows`, как и у `ModelDownloadScope.allowingNetwork`, — чтобы тело могло свободно
    /// бросать ошибку теста, не заставляя вызывающий код заворачивать её во что-то ещё.
    func withExclusiveAccess<T>(_ body: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await body()
    }

    /// Синхронная (без промежуточного `await`) проверка и захват — либо замок свободен и
    /// захватывается немедленно, либо вызывающий встаёт в очередь и ждёт `resume()` из
    /// `release()`.
    private func acquire() async {
        if !isLocked {
            isLocked = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    /// Передаёт замок следующему в очереди, а если очередь пуста — освобождает его.
    private func release() {
        if waiters.isEmpty {
            isLocked = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
