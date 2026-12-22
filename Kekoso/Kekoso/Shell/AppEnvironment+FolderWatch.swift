//
//  AppEnvironment+FolderWatch.swift
//  Kekoso
//

import Foundation

/// Наблюдатель за папкой (R24, R26, R27, Task 28) — вынесен из `AppEnvironment.swift`
/// отдельным файлом: сюжет самостоятельный (настройка → наблюдатель → очередь) и с конвейером
/// диктовки пересекается только через `transcriptionQueue`.
extension AppEnvironment {
    // MARK: - Наблюдатель за папкой (R24, R26, R27, Task 28)

    /// Пересобирает наблюдателя за папкой после смены настройки в `TranscribeView` (выбор новой
    /// папки, отключение) — тот же приём, что `reconfigureHotkey()`: настройка меняется снаружи,
    /// здесь только применяется к живому состоянию.
    func reconfigureFolderWatch() {
        startFolderWatchingIfNeeded()
    }

    /// Поднимает `FolderWatcher` на сохранённый путь, если он есть, и останавливает прежний —
    /// вызывается и из `init` (путь мог быть выбран в прошлом сеансе), и из
    /// `reconfigureFolderWatch()`. Недоступность папки на диске (отключённый том, удалённая
    /// папка) не мешает ни этому методу, ни запуску приложения — `FolderWatcher` сама сообщает
    /// об этом асинхронно через `.unavailable` (`handleFolderWatchEvent`), а не бросает и не
    /// блокирует создание.
    func startFolderWatchingIfNeeded() {
        folderWatchTask?.cancel()
        folderWatchTask = nil
        folderWatcher = nil

        guard let path = preferences.watchedFolderPath else { return }

        let watcher = FolderWatcher(folderURL: URL(fileURLWithPath: path))
        folderWatcher = watcher
        folderWatchTask = Task { @MainActor [weak self] in
            for await event in watcher.events {
                self?.handleFolderWatchEvent(event)
            }
        }
    }

    /// Реагирует на одно решение наблюдателя: дописанный файл проверяется на повтор через
    /// `FolderWatchLogic`/`watchedFolderProcessedFiles` (R27, AC25 — переживает перезапуск) и
    /// уходит в очередь; недоступность папки (AC26) идёт в `appState.lastError` тем же каналом,
    /// что и остальные отказы этого файла (см. doc-комментарий `DeviceChangeNoticeLogic`).
    private func handleFolderWatchEvent(_ event: FolderWatchEvent) {
        switch event {
        case .fileReady(let url):
            enqueueWatchedFile(url)
        case .unavailable(let message):
            appState.lastError = message
        }
    }

    /// Ставит дописанный файл в очередь, если он ещё не обрабатывался (R27, AC25). Без живой
    /// очереди (`transcriptionQueue == nil`) — no-op, тот же приём мягкого отсутствия, что и у
    /// остальных опциональных зависимостей этого файла: наблюдатель не должен падать оттого, что
    /// хранилища на диске не собрались.
    private func enqueueWatchedFile(_ url: URL) {
        guard let transcriptionQueue else { return }
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64 else {
            return
        }

        let id = FolderWatchLogic.ProcessedFileID(path: url.path, size: size)
        guard !FolderWatchLogic.isProcessed(id, in: preferences.watchedFolderProcessedFiles) else { return }

        transcriptionQueue.enqueue(.file(url))

        var current = preferences
        current.watchedFolderProcessedFiles = FolderWatchLogic.recordProcessed(
            id,
            in: preferences.watchedFolderProcessedFiles
        )
    }
}
