//
//  AppEnvironment+History.swift
//  Kekoso
//

import Foundation
import os

/// Уборка истории по сроку хранения (`HistoryRetention`) — вынесена из `AppEnvironment.swift`
/// отдельным файлом по той же причине, что наблюдение за папкой и входящие ссылки: основной
/// файл окружения упирается в предел длины, который держит swiftlint.
extension AppEnvironment {
    /// Убирает историю старше выбранного срока (`AppPreferences.historyRetention`).
    ///
    /// Зовётся дважды: на запуске приложения — иначе срок хранения не соблюдался бы у того,
    /// кто неделями не открывает настройки, — и сразу после смены самого срока в разделе
    /// Configuration, чтобы обещание «старше месяца удаляется» выполнялось в момент выбора,
    /// а не при следующем запуске.
    ///
    /// Уходит с главного актора: `readAll` читает весь файл истории, и на длинной истории это
    /// заметная пауза, а держать её на запуске приложения (или на щелчке по пикеру) нечем
    /// оправдать. Отсечка считается **до** ухода в фон — «сейчас» должно быть моментом
    /// решения, а не моментом, когда до задачи дошла очередь.
    func pruneHistory() {
        let retention = preferences.historyRetention
        guard let cutoff = HistoryRetentionLogic.cutoff(from: Date(), retention: retention) else { return }

        let pruners = historyPruners
        let logger = logger
        Task.detached(priority: .utility) {
            for pruner in pruners {
                do {
                    let removed = try pruner.removeRecords(olderThan: cutoff)
                    if removed > 0 {
                        logger.info("history pruned: \(removed, privacy: .public) records older than the retention limit")
                    }
                } catch {
                    // Уборка — не то, ради чего человек запускал приложение: не сумели убрать
                    // (файл повреждён, диск занят) — записи просто остаются на месте до
                    // следующего раза.
                    logger.error("history pruning failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }
}
