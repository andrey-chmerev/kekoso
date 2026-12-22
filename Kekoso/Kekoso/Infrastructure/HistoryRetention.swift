//
//  HistoryRetention.swift
//  Kekoso
//

import Foundation

/// Сколько история живёт на диске, прежде чем приложение уберёт её само.
///
/// Речь именно об истории — текстах, а не о звуке: Kekoso не пишет диктовку в файл, звук
/// живёт в памяти ровно до конца распознавания (см. `MicrophoneCapture`), а на диск попадают
/// только расшифровки (`TranscriptHistory`, `FileTranscriptStore`). Поэтому и подпись
/// в настройках говорит «history», а не «recordings»: обещать удаление записей, которых
/// не существует, значило бы обещать несделанное.
///
/// `String`-значения — ключи хранения (`AppPreferences.historyRetention`), переименование
/// кейса задним числом сбрасывает выбор человека на `.forever`.
nonisolated enum HistoryRetention: String, CaseIterable, Codable {
    case forever, day, week, twoWeeks, month, sixMonths, year

    /// Подпись пункта в настройках, на языке интерфейса.
    var title: String {
        switch self {
        case .forever: return Localized.text("Forever")
        case .day: return Localized.text("1 day")
        case .week: return Localized.text("1 week")
        case .twoWeeks: return Localized.text("2 weeks")
        case .month: return Localized.text("1 month")
        case .sixMonths: return Localized.text("6 months")
        case .year: return Localized.text("1 year")
        }
    }

    /// Срок жизни записи в календарных единицах — `nil` у `.forever`, которому нечего считать.
    ///
    /// Календарные единицы, а не секунды: «1 месяц» человек понимает как «то же число
    /// следующего месяца», а не как 30 суток, и на переходе через февраль или через сдвиг
    /// летнего времени эти два ответа расходятся. Считать в секундах означало бы удалять
    /// записи на день-два раньше или позже обещанного, причём молча.
    var span: (component: Calendar.Component, value: Int)? {
        switch self {
        case .forever: return nil
        case .day: return (.day, 1)
        case .week: return (.day, 7)
        case .twoWeeks: return (.day, 14)
        case .month: return (.month, 1)
        case .sixMonths: return (.month, 6)
        case .year: return (.year, 1)
        }
    }
}

/// Решения о сроке хранения — чистые функции от даты, без файлов и без `Date()` внутри.
///
/// Вынесено из хранилищ по той же причине, что `DictationLogic` из координатора: «какие
/// записи считаются устаревшими» — вопрос, который обязан проверяться тестами на любой дате,
/// включая границы (ровно на отсечке, за миллисекунду до и после), а не только на «сейчас»
/// машины, где тест запустили.
nonisolated enum HistoryRetentionLogic {
    /// Дата отсечки: всё, что строго старше неё, подлежит уборке. `nil` — уборки нет вовсе
    /// (`.forever`, а также срок, который календарь почему-то не смог отсчитать назад).
    static func cutoff(
        from now: Date,
        retention: HistoryRetention,
        calendar: Calendar = .current
    ) -> Date? {
        guard let span = retention.span else { return nil }
        return calendar.date(byAdding: span.component, value: -span.value, to: now)
    }

    /// Пережила ли запись отсечку. Ровно на отсечке запись остаётся: граница включительная
    /// в пользу человека — «хранить неделю» не должно терять запись семидневной давности
    /// на секунду раньше, чем обещано.
    static func survives(date: Date, cutoff: Date?) -> Bool {
        guard let cutoff else { return true }
        return date >= cutoff
    }
}

/// Уборка устаревших записей — то, что оба хранилища истории (`TranscriptHistory` для диктовок
/// и `FileTranscriptStore` для расшифровок файлов и ссылок) умеют одинаково.
///
/// Отдельный протокол, а не метод в `TranscriptStoring`/`FileTranscriptStoring`: те описывают,
/// что хранилище умеет для своего потребителя (координатор диктовки, очередь расшифровок),
/// и уборка по сроку к их работе отношения не имеет. Зато у неё есть свой единственный
/// потребитель — `AppEnvironment`, который проходит по обоим хранилищам одним циклом, не
/// зная, что в них лежит.
///
/// `Sendable` — потому что уборка уходит с главного актора: чтение всей истории на запуске
/// приложения не должно задерживать появление окна.
protocol HistoryPruning: Sendable {
    /// Удаляет записи старше `cutoff` и возвращает, сколько удалила.
    ///
    /// `nonisolated` явно: проект собран с `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, и без
    /// пометки требование оказывается на главном акторе — при том что единственный вызывающий
    /// (`AppEnvironment.pruneHistory`) намеренно уводит уборку в `Task.detached`, чтобы чтение
    /// всей истории не задерживало появление окна. То есть контракт и его использование
    /// расходились, и компилятор об этом говорил.
    ///
    /// Отсечка приходит снаружи (`HistoryRetentionLogic.cutoff(from:retention:)`), а не
    /// считается внутри: хранилище не должно знать ни про настройку, ни про календарь, ни
    /// про то, который сейчас час, — иначе его нельзя проверить тестом на границе.
    @discardableResult
    nonisolated func removeRecords(olderThan cutoff: Date) throws -> Int
}
