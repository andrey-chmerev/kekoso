//
//  TranscriptionQueue+Completion.swift
//  Kekoso
//

import Foundation

/// Канал завершения (Task 22) — в собственном расширении и собственном файле, а не в теле
/// класса: тело класса у верхней границы `type_body_length`, а `TranscriptionQueue.swift` — у
/// границы длины файла, и следующая же строка в нём стоила бы гейта на линте. `run(_:)`
/// (`TranscriptionQueue+Execution.swift`) и `cancel(_:)` вызывают эти функции, а не пишут в
/// словари напрямую — закрытие канала и запоминание исхода идут одной операцией, и раздельные
/// вызовы рано или поздно разошлись бы (закрыли канал, забыв записать результат для дубля, или
/// наоборот).
extension TranscriptionQueue {
    /// Закрывает канал задачи терминальным исходом — вызывает его ровно один раз и снимает из
    /// `completionChannels`; сам исход остаётся в `completionResults` для дубля, поставленного
    /// позже тем же источником (см. `duplicateCompletion(for:)`), пока запись не вытеснена
    /// лимитом (`completionResultsCapacity` — REV-3, см. doc-комментарий `completionResults`).
    func completeChannel(_ jobID: UUID, with outcome: TranscriptionCompletion) {
        completionResults[jobID] = outcome
        completionResultOrder.append(jobID)
        evictOldestCompletionResultsIfNeeded()
        completionChannels.removeValue(forKey: jobID)?(outcome)
    }

    /// Вытесняет старейшие записи `completionResults` сверх `completionResultsCapacity` — REV-3:
    /// без этого словарь пополнялся бы на каждое завершение любой задачи и никогда не очищался,
    /// накапливая полный текст расшифровки (до сотен тысяч символов) на всё время жизни процесса
    /// меню-бара.
    ///
    /// Кандидаты на вытеснение — только записи, чьих задач уже нет в `jobs` (REV-22): слепое
    /// вытеснение по одному лишь порядку постановки не глядело, жива ли задача в списке, и
    /// вышибало результат задачи, которая осталась в `jobs` (обычное дело для наблюдения за
    /// папкой — человек не убирал завершённую строку). `duplicateCompletion(for:)` тогда находила
    /// задачу по источнику, но не находила её результат, и повторный запрос по тому же файлу
    /// зависал в вечном «уже обрабатывается». По конструкции `remove(_:)`/`removeFinished()` и так
    /// снимают запись из `completionResultOrder`/`completionResults` в тот же момент, когда задача
    /// уходит из `jobs` (см. их тела) — значит запись, оставшаяся здесь без своей задачи, могла бы
    /// появиться только при рассинхронизации, но проверка ниже дешёвая и делает инвариант явным,
    /// а не подразумеваемым.
    ///
    /// Если среди накопленных записей ни одной вытеснить нельзя (все задачи ещё в `jobs` —
    /// типичный случай нескольких сотен файлов из наблюдаемой папки), словарь на этот вызов
    /// остаётся длиннее `completionResultsCapacity`: это сознательный компромисс, — результат
    /// живой задачи не должен пропадать ради потолка по размеру, вытеснение обязано лишь
    /// притормаживать рост, а не ломать повторный запрос.
    private func evictOldestCompletionResultsIfNeeded() {
        guard completionResultOrder.count > completionResultsCapacity else { return }
        let liveJobIDs = Set(jobs.map(\.id))
        let staleJobIDs = completionResultOrder.filter { !liveJobIDs.contains($0) }
        guard !staleJobIDs.isEmpty else { return }

        let staleJobIDSet = Set(staleJobIDs)
        for jobID in staleJobIDs {
            completionResults.removeValue(forKey: jobID)
        }
        completionResultOrder.removeAll { staleJobIDSet.contains($0) }
    }

    /// Извещает канал задачи о нетерминальном событии — паузе ради диктовки (Task 27): канал не
    /// закрывается и не попадает в `completionResults` (пауза — не результат для дубля), задача
    /// доедет сама, и следом придёт один из терминальных случаев через `completeChannel(_:with:)`.
    func notifyChannelWaitingForDictation(_ jobID: UUID) {
        completionChannels[jobID]?(.waitingForDictation)
    }

    /// Итог повторной постановки того же источника (см. `enqueue`) — уже случившийся терминальный
    /// результат исходной задачи, если он есть в `completionResults`, и явный отказ-дубль иначе:
    /// исходная задача ещё ждёт своей очереди или выполняется, и молчание здесь неотличимо было
    /// бы от исчезнувшей ссылки — вызывающему с каналом обязано прийти значение (Task 22).
    func duplicateCompletion(for source: JobSource) -> TranscriptionCompletion {
        guard let existingID = jobs.first(where: { $0.source == source })?.id else { return .duplicate }
        return completionResults[existingID] ?? .duplicate
    }
}
