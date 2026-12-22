//
//  MCPConfirmationLogic.swift
//  KekosoMCPKit
//

import Foundation

/// Машина состояний заявки на подтверждение разрушительного действия (`vocabulary_remove`,
/// `model_remove`): агенту эти инструменты доступны, но вызов не делает ничего, кроме как
/// кладёт заявку — реально удаляет только человек, нажавший «подтвердить» в окне Kekoso.
///
/// Заявка обязана иметь срок жизни, и опрос по истёкшей заявке обязан вернуть статус,
/// отличный от того, что был до истечения. Заявка без TTL, отвечающая на первый и на сотый
/// опрос одинаково (`pending`), читается агентом как «ещё выполняется» бесконечно долго —
/// а самый вероятный сценарий не «человек нажмёт через секунду», а «человек не подошёл
/// к экрану». Агент, не получивший `expired`, пойдёт дальше как будто удаление случилось,
/// и соврёт своему хозяину, что задача выполнена. Поэтому каждый статус несёт свой текст,
/// и ни один, кроме `confirmed`, не читается как «сделано».
///
/// `now:` передаётся явным параметром, а не читается из системных часов внутри: тип обязан
/// оставаться чистой функцией, которую можно проверить на границе TTL без `sleep` и без
/// гонки между временем теста и временем машины.
public nonisolated enum MCPConfirmationLogic {

    /// Итог заявки для агента. Не бинарный «да/нет» — у каждого статуса своё продолжение:
    /// `expired` и `unknown` требуют переспросить человека или создать заявку заново,
    /// а не считать действие выполненным.
    public enum Status: Sendable, Equatable {
        case pending
        case confirmed
        case denied
        case expired
        case unknown
    }

    /// Решение человека, принятое до истечения TTL или после — `status(of:now:)` не
    /// пересматривает уже принятое решение временем, прошедшим после него (см. ниже).
    public enum Decision: Sendable, Equatable {
        case confirmed
        case denied
    }

    /// Заявка на разрушительное действие. `id` — то, чем агент опознаёт её при повторном
    /// опросе; `createdAt` и `ttl` вместе задают дедлайн; `decision` — решение человека,
    /// если оно уже принято (`nil`, пока заявка висит без ответа).
    public struct Request: Sendable, Equatable {
        public let id: UUID
        public let createdAt: Date
        public let ttl: TimeInterval
        public let decision: Decision?

        public init(id: UUID, createdAt: Date, ttl: TimeInterval, decision: Decision? = nil) {
            self.id = id
            self.createdAt = createdAt
            self.ttl = ttl
            self.decision = decision
        }
    }

    /// Статус заявки на момент `now`. Хранилище заявок передаёт `nil`, если `id` в нём не
    /// найден — опечатанный или уже вычищенный UUID обязан дать `.unknown`, а не молчаливо
    /// читаться как `.pending`: агент, спросивший про чужую заявку, должен это понять сразу,
    /// а не ждать ответа, которого никогда не будет.
    ///
    /// Решение человека, если оно уже принято, не пересматривается TTL: TTL защищает только
    /// заявку без ответа. Как только человек нажал «подтвердить» или «отклонить» — неважно,
    /// за секунду до дедлайна или задолго до него, — дальнейший ход часов не отменяет решение.
    /// Обратное поведение было бы хуже бага: удаление, которое человек разрешил, откатывалось
    /// бы само по себе только потому, что агент опросил статус чуть позже.
    public static func status(of request: Request?, now: Date) -> Status {
        guard let request else { return .unknown }
        if let decision = request.decision {
            return decision == .confirmed ? .confirmed : .denied
        }
        // Граница ровно в дедлайн трактуется как «уже истекла»: TTL описывает окно, ВНУТРИ
        // которого заявка жива, а не момент, секундой позже которого она умирает. Разрешительная
        // трактовка (`now == deadline` ещё `.pending`) продлевала бы жизнь заявки на неопределённый
        // срок из-за обычной задержки между «now» вызывающего кода и настенным временем — а
        // разрушительное действие в случае сомнения обязано склоняться к отказу, а не к разрешению.
        let deadline = request.createdAt.addingTimeInterval(request.ttl)
        return now < deadline ? .pending : .expired
    }

    /// Текст для агента — свой на каждый статус, и только `confirmed` описывает действие как
    /// выполненное. `expired` и `unknown` явно просят создать заявку заново или переспросить
    /// человека, `denied` явно говорит, что действия не было, `pending` явно просит подождать —
    /// ни один из них не оставляет агенту повода решить, что удаление уже случилось.
    public static func message(for status: Status) -> String {
        switch status {
        case .pending:
            return "Waiting for the user to confirm or deny this action in Kekoso. Ask again shortly."
        case .confirmed:
            return "The user confirmed this action, and it has been performed."
        case .denied:
            return "The user denied this action. It was not performed."
        case .expired:
            return "This confirmation request expired before the user responded, and the action " +
                "was not performed. Create a new request if it is still needed."
        case .unknown:
            return "No confirmation request exists for this id — it may be mistyped or already " +
                "cleaned up. Create a new request if the action is still needed."
        }
    }
}
