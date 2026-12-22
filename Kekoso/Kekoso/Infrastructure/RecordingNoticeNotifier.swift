//
//  RecordingNoticeNotifier.swift
//  Kekoso
//

import Foundation
import os
import UserNotifications

/// Чистое решение о доставке: можно ли слать уведомление при таком статусе разрешения.
///
/// Вынесено из класса тем же приёмом, что `CompletionNotifierLogic` рядом: сам класс держит
/// `UNUserNotificationCenter`, который в прогоне не подменить, а решение проверять надо — это
/// оно, а не отправка, отвечает за AC9 «нет разрешения — приложение молчит».
nonisolated enum RecordingNoticeLogic {
    /// `provisional` включён наравне с `authorized` намеренно: временное разрешение выдаётся
    /// без вопроса человеку и означает «показывать тихо», а тихое сообщение о подмене
    /// микрофона — ровно тот случай, ради которого этот уровень и существует.
    ///
    /// Всё остальное (`notDetermined`, `denied`) — молчание: единственный момент, когда этот
    /// тип работает, — середина диктовки в чужом приложении, и системный промпт поверх чужой
    /// работы был бы худшим из возможных мест.
    static func shouldDeliver(status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional:
            return true
        case .notDetermined, .denied:
            return false
        @unknown default:
            // Незнакомый статус трактуется как «нельзя»: молчание — безопасная сторона, а
            // неизвестный уровень доверия не повод шуметь поверх чужой работы.
            return false
        }
    }

    /// Стоит ли спросить разрешение сейчас (REV-57): только если система его ещё не спрашивала.
    /// `denied` — человек уже ответил, повторный вопрос система всё равно не покажет; выданное
    /// разрешение спрашивать не о чем.
    static func shouldRequestPermission(status: UNAuthorizationStatus) -> Bool {
        status == .notDetermined
    }
}

/// Доставка ненавязчивого сообщения о записи, когда показать его в панели негде (R6).
///
/// За протоколом по той же причине, что `TrialStatusProviding` и `UpdateChecking`: панель
/// записи не должна знать, что за её уведомлением стоит `UNUserNotificationCenter`.
@MainActor
protocol RecordingNoticeDelivering: AnyObject {
    func deliver(_ text: String)

    /// Спрашивает разрешение на уведомления, если система его ещё не спрашивала (REV-57).
    /// Вызывается в момент, когда человек сам включает функцию, которая иначе не сможет ничего
    /// сказать (успешный «Verify» ключа в Integrations), — а не посреди диктовки.
    func requestPermissionIfNeeded()
}

/// Отправляет сообщение диктовки в Notification Center — молча, если разрешения нет.
///
/// **Почему отдельный тип, а не метод `CompletionNotifier`.** Тот уведомляет о завершении
/// пакета файлов и весь построен вокруг этого: пороги длительности, «одно уведомление на
/// пакет», глушение при открытом разделе Transcribe. Сообщение диктовки — разовое, про другое
/// событие и с другими правилами; вложить его туда значило бы сломать оба контракта.
///
/// **Почему разрешение не запрашивается при доставке.** Запрос показывает системный промпт, а
/// единственный момент, когда доставка работает, — середина диктовки в чужом приложении:
/// человек говорит, и модальный вопрос поверх его работы был бы худшим из возможных мест (HIG:
/// не спрашивать разрешение в момент, когда человек занят другим). Спрашивают в свой момент те,
/// кому уведомление нужно: очередь файлов — на первом длинном файле
/// (`CompletionNotifier.noteFileDuration`), перевод — на успешном «Verify» ключа
/// (`requestPermissionIfNeeded()`, REV-57: отказы перевода и «перевод не настроен» идут только
/// этим каналом, и без разрешения человек не услышал бы их вовсе). Если человек разрешения не
/// дал, уведомление просто не уйдёт — деградация молчанием, как и везде в проекте (AC9).
///
/// **Почему реализует ещё и `MCPVocabularyChangeNotifying` (REV-8).** Уведомление о правиле
/// словаря, которое поменял агент MCP, — та же самая доставка «покажи строку, а без разрешения
/// смолчи», без собственных правил вроде порогов `CompletionNotifier`. Заводить для него второй
/// класс вокруг того же `UNUserNotificationCenter` значило бы продублировать код, который не
/// отличается по правилам доставки — см. doc-комментарий `MCPVocabularyChangeNotifying`.
@MainActor
final class RecordingNoticeNotifier: RecordingNoticeDelivering, MCPVocabularyChangeNotifying {
    private let center: UNUserNotificationCenter
    private let logger = Logger(subsystem: "app.kekoso.Kekoso", category: "recording-notice")

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func deliver(_ text: String) {
        center.getNotificationSettings { settings in
            guard RecordingNoticeLogic.shouldDeliver(status: settings.authorizationStatus) else {
                return
            }
            // Колбэк приходит не на главном потоке, а отправка живёт на нём — отсюда хоп.
            // `[weak self]` объявлен ровно один раз, в задаче: внешнее замыкание ссылку не
            // держит, а вложенное захватывает константу, а не переменную-ящик.
            Task { @MainActor [weak self] in
                self?.send(text)
            }
        }
    }

    func requestPermissionIfNeeded() {
        center.getNotificationSettings { settings in
            guard RecordingNoticeLogic.shouldRequestPermission(status: settings.authorizationStatus) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.center.requestAuthorization(options: [.alert])
                } catch {
                    self.logger.error("""
                        failed to request notification authorization: \
                        \(String(describing: error), privacy: .public)
                        """)
                }
            }
        }
    }

    /// Уровень `active`, а не Time Sensitive: это подпись о ходе записи, а не срочное событие,
    /// и пробивать фокусные режимы человека она не должна — то же правило, что у уведомления
    /// о завершении расшифровки.
    private func send(_ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "Kekoso"
        content.body = text
        content.interruptionLevel = .active

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request) { [logger] error in
            guard let error else { return }
            let message = "failed to schedule recording notice: \(String(describing: error))"
            logger.error("\(message, privacy: .public)")
        }
    }
}
