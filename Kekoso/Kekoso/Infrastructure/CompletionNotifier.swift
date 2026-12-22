//
//  CompletionNotifier.swift
//  Kekoso
//

import Foundation
import os
import UserNotifications

// MARK: - Чистая логика (R29)

/// Чистые решения уведомителя о завершении пакета (R29): когда просить разрешение и когда
/// слать сводное уведомление. Вынесены из `CompletionNotifier` тем же приёмом, что и
/// `TranscriptionQueueLogic`/`PermissionsUnlockLogic` — системные вызовы (`UNUserNotificationCenter`)
/// в решении не участвуют, поэтому оно тестируется без них.
nonisolated enum CompletionNotifierLogic {
    /// Порог длительности, начиная с которого файл считается «длинным» (Done задачи 26:
    /// «разрешение спрашивается при постановке первого длинного файла»). Точного числа в
    /// спецификации нет — 5 минут выбраны как граница, за которой пользователь обычно уже не
    /// сидит и ждёт короткую расшифровку, а уходит по делам, то есть ровно то состояние, в
    /// котором уведомление о завершении вообще имеет смысл.
    static let longFileThreshold: TimeInterval = 5 * 60

    static func isLongFile(duration: TimeInterval) -> Bool {
        duration >= longFileThreshold
    }

    /// Просить ли разрешение прямо сейчас — только у первого длинного файла (HIG: разрешение
    /// обязательно, но не должно спрашиваться при запуске приложения). Короткие файлы разрешения
    /// не просят вовсе: если весь пакет уместился в пару минут, уведомление по его завершении
    /// пользователю уже не нужно — он и так рядом. `hasRequestedBefore` глушит повторные попытки:
    /// системный промпт показывается один раз, дальше — либо тишина, либо `denied`.
    static func shouldRequestPermission(duration: TimeInterval, hasRequestedBefore: Bool) -> Bool {
        !hasRequestedBefore && isLongFile(duration: duration)
    }

    /// Стоит ли отправить сводное уведомление о завершении пакета (Done задачи 26: «одно сводное
    /// на пакет», «если окно активно и раздел открыт — уведомления нет»).
    ///
    /// - Parameters:
    ///   - windowActive: активно ли главное окно приложения прямо сейчас.
    ///   - sectionOpen: открыт ли раздел `Transcribe`. Результат виден без уведомления, только
    ///     когда выполнены оба условия разом — активное окно, открытое на другом разделе,
    ///     результата не показывает, и уведомление всё равно нужно.
    ///   - completedCount: сколько задач очереди сейчас в терминальном состоянии (`.done`,
    ///     `.failed` и `.cancelled` — все одинаково, без деления на исход, см. doc-комментарий
    ///     `CompletionNotifier`). Вызывается только когда очередь опустела (не осталось ни
    ///     ожидающих, ни активных задач) — ноль здесь значит «в очереди никогда ничего не было»,
    ///     а не «ещё не закончили».
    ///   - alreadyNotified: сводное уведомление по этому пакету уже отправлено — второй раз для
    ///     тех же файлов оно не уходит (HIG: «avoid sending multiple notifications for the same
    ///     thing»).
    static func shouldNotify(
        windowActive: Bool,
        sectionOpen: Bool,
        completedCount: Int,
        alreadyNotified: Bool
    ) -> Bool {
        guard completedCount > 0, !alreadyNotified else { return false }
        return !(windowActive && sectionOpen)
    }
}

// MARK: - Уведомитель

/// Узкая поверхность уведомителя, видимая наружу — по образцу `TemporaryMediaStoring`.
/// Конкретный `UNUserNotificationCenter` остаётся деталью реализации (`CompletionNotifier`).
///
/// `TranscriptionQueue` вызывает эти методы на своих структурных переходах (задача взята в
/// работу, очередь опустела) и не обращается к системным уведомлениям напрямую — та же
/// инверсия зависимости, что и у остальных её зависимостей.
@MainActor
protocol CompletionNotifying {
    /// Длительность нового файла стала известна (после `MediaProbe` или скачивания ссылки) —
    /// уведомитель сам решает, длинный ли это файл и стоит ли попросить разрешение
    /// (`CompletionNotifierLogic.shouldRequestPermission`).
    func noteFileDuration(_ duration: TimeInterval)

    /// Очередь взяла задачу в работу — открывает новый пакет: следующее опустение снова может
    /// дать уведомление, даже если за предыдущий пакет уже отправлялось.
    func queueDidBecomeBusy()

    /// Очередь опустела — не осталось ни ожидающих, ни активных задач.
    /// - Parameter completedCount: сколько задач сейчас в терминальном состоянии.
    func queueDidBecomeIdle(completedCount: Int)
}

/// Уведомитель о завершении пакета файлов/ссылок (R29) — сводное уведомление через
/// `UNUserNotificationCenter`, без уведомления на каждый файл и без уведомления об ошибке
/// отдельно от остальных (HIG: «use an alert — not a notification — to display an error
/// message» — ошибка уже видна строкой очереди, `TranscribeViewLogic.statusText`, отдельного
/// уведомления под неё не заведено; `.failed` и `.cancelled` для решения этого типа не отличаются
/// от `.done`, см. `CompletionNotifierLogic.shouldNotify`).
///
/// `isWindowActive`/`isSectionOpen` — замыкания, а не хранимое состояние: реальные значения
/// читает сборка `AppEnvironment` (Task 28), этот тип не знает, что такое главное окно и раздел
/// `Transcribe`, только спрашивает актуальное значение в момент решения.
@MainActor
final class CompletionNotifier: CompletionNotifying {
    private let center: UNUserNotificationCenter
    private let isWindowActive: () -> Bool
    private let isSectionOpen: () -> Bool
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "completion-notifier")

    private var hasRequestedPermission = false
    private var alreadyNotifiedForBatch = false

    /// - Parameters:
    ///   - isWindowActive: по умолчанию `{ false }` — до сборки `AppEnvironment` (Task 28) тип
    ///     ведёт себя так, будто окно никогда не активно, то есть уведомление ничем не глушится.
    ///   - isSectionOpen: тот же приём, что и `isWindowActive`.
    init(
        center: UNUserNotificationCenter = .current(),
        isWindowActive: @escaping () -> Bool = { false },
        isSectionOpen: @escaping () -> Bool = { false }
    ) {
        self.center = center
        self.isWindowActive = isWindowActive
        self.isSectionOpen = isSectionOpen
    }

    func noteFileDuration(_ duration: TimeInterval) {
        guard CompletionNotifierLogic.shouldRequestPermission(
            duration: duration,
            hasRequestedBefore: hasRequestedPermission
        ) else { return }

        // Помечается сразу, а не после ответа: система показывает системный промпт только на
        // первый вызов `requestAuthorization` за жизнь приложения — повторный для того же
        // длинного файла, попавшего в очередь второй раз до ответа пользователя, не нужен.
        hasRequestedPermission = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.center.requestAuthorization(options: [.alert])
            } catch {
                let message = "failed to request notification authorization: \(String(describing: error))"
                self.logger.error("\(message, privacy: .public)")
            }
        }
    }

    func queueDidBecomeBusy() {
        alreadyNotifiedForBatch = false
    }

    func queueDidBecomeIdle(completedCount: Int) {
        guard CompletionNotifierLogic.shouldNotify(
            windowActive: isWindowActive(),
            sectionOpen: isSectionOpen(),
            completedCount: completedCount,
            alreadyNotified: alreadyNotifiedForBatch
        ) else { return }

        alreadyNotifiedForBatch = true
        send(completedCount: completedCount)
    }

    /// Уровень `active` — намеренно не Time Sensitive (HIG, Context задачи 26): завершение
    /// расшифровки не должно пробивать фокусные режимы пользователя.
    private func send(completedCount: Int) {
        let content = UNMutableNotificationContent()
        content.title = Localized.text("Transcription complete")
        content.body = completedCount == 1
            ? Localized.text("1 file is ready.")
            : Localized.text("\(completedCount) files are ready.")
        content.interruptionLevel = .active

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request) { [logger] error in
            guard let error else { return }
            let message = "failed to schedule completion notification: \(String(describing: error))"
            logger.error("\(message, privacy: .public)")
        }
    }
}
