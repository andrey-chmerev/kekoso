//
//  ShortcutBinding.swift
//  Kekoso
//

import Foundation

/// Чем человек запускает действие. Три формы, а не один тип с полем-дискриминатором,
/// потому что физически это три разных потока событий тапа (`flagsChanged`, `keyDown`/`keyUp`,
/// `otherMouseDown`/`otherMouseUp`), и смешивать их в одну структуру означало бы держать
/// поля, которые для двух форм из трёх не имеют смысла.
nonisolated enum ShortcutTrigger: Codable, Equatable {
    /// Одиночный модификатор: событие `flagsChanged` плюс device-dependent бит стороны
    /// (см. `HotkeyKeyCode.pressedMask(forKeyCode:)`) — маска флагов сама по себе стороны
    /// не различает.
    case modifier(keyCode: Int)

    /// Комбинация «модификаторы + обычная клавиша»: `keyDown`/`keyUp` плюс маска флагов.
    /// `modifiers` — сырые биты `CGEventFlags`, а не `NSEvent.ModifierFlags`: сочетание
    /// разбирается на уровне `CGEventTap`, и лишнее преобразование туда-обратно ничего не
    /// даёт, кроме риска разъехаться с источником события.
    case combination(keyCode: Int, modifiers: UInt64)

    /// Кнопка мыши 2…31 (`mouseEventButtonNumber`). Левая и правая (0 и 1) сюда не попадают:
    /// назначить старт диктовки на левый клик значило бы отобрать у человека мышь целиком —
    /// решение зафиксировано в Decision Log research.md за 2026-08-24, здесь только тип.
    case mouseButton(number: Int)
}

/// Стандартные действия имеют прежние ключи. Идентификатор профиля переживает переименование.
nonisolated enum ShortcutAction: Hashable, RawRepresentable, Codable {
    case toggleRecording, cancelRecording, pushToTalk, mouse

    /// Полноценная сессия диктовки с переводом результата (R11): в отличие от записи созвона
    /// ниже, это действие идёт **через** `ShortcutStateMachine` — тем же путём, что и
    /// `toggleRecording` (общее окно дребезга, общий инвариант «одна сессия за раз», общая
    /// проверка конфликтов и `survivesSecureInput`), только эффект `.start` несёт наружу
    /// именно это действие, чтобы координатор знал, что результат нужно ещё и перевести
    /// (research.md, Decision Log «Действие сессии едет через эффект автомата»).
    case translateDictation

    /// Запуск и остановка записи созвона одним и тем же жестом.
    ///
    /// Пятое действие стоит особняком от четырёх диктовочных: оно не входит в сессию диктовки и
    /// не проходит через `ShortcutStateMachine` (см. `EventTapHotkeyMonitor.respond`). Тот
    /// автомат описывает жизненный цикл **одной** записи голоса — start/end/cancel/дозор
    /// отпускания, — а запись созвона идёт параллельно диктовке и своих состояний в нём не
    /// имеет. Протащить её туда пятым действием значило бы сломать инвариант «одна сессия за
    /// раз», на котором стоит весь автомат.
    case callRecording
    case profile(UUID)

    /// Фиксированные слоты настроек. Сочетания профилей дополняют их в ShortcutBindings.
    static let allCases: [Self] = [
        .toggleRecording, .cancelRecording, .pushToTalk, .mouse, .translateDictation, .callRecording
    ]

    var rawValue: String {
        switch self {
        case .toggleRecording: "toggleRecording"
        case .cancelRecording: "cancelRecording"
        case .pushToTalk: "pushToTalk"
        case .mouse: "mouse"
        case .translateDictation: "translateDictation"
        case .callRecording: "callRecording"
        case .profile(let id): "profile." + id.uuidString
        }
    }

    init?(rawValue: String) {
        if let action = Self.allCases.first(where: { $0.rawValue == rawValue }) {
            self = action
        } else if rawValue.hasPrefix("profile."), let id = UUID(uuidString: String(rawValue.dropFirst(8))) {
            self = .profile(id)
        } else {
            return nil
        }
    }
}

extension ShortcutAction {
    /// Участвует ли действие в сессии диктовки. Единственное исключение — запись созвона.
    var belongsToDictationSession: Bool { self != .callRecording }
}

/// Полный набор назначений: какое действие каким `ShortcutTrigger` запускается.
///
/// Отсутствующий слот — отсутствующий ключ словаря, а не специальное «пустое» значение
/// `ShortcutTrigger`: у типа триггера и так три полноправных формы, и заводить четвёртую
/// ради «ничего не назначено» означало бы разрешать бессмысленные состояния (что делает
/// матчинг событий с «пустым» триггером?), которые словарь исключает по построению.
nonisolated struct ShortcutBindings: Codable, Equatable {
    /// Плоская пара «действие → триггер» — формат хранения на диске.
    ///
    /// `Dictionary<ShortcutAction, ShortcutTrigger>` не годится для прямого `Codable`:
    /// стандартная синтезированная кодировка словаря с не-`String`/`Int` ключом раскладывает
    /// его в плоский чередующийся массив `[ключ1, значение1, ключ2, значение2, …]` и декодирует
    /// его тем же способом строго типизированной парой обращений — стоит одному элементу не
    /// разобраться (например, действию из будущей версии приложения), как падает decode всего
    /// массива целиком, а с ним и все остальные, уже известные назначения. Разбор через
    /// поэлементный `Entry` с `action: String` даёт то же самое место отказа только для одной
    /// пары, а не для всего набора — ровно то, что требует деградация «мусор от старой/новой
    /// версии не роняет остальное» (тот же приём, что уже применён в `AppPreferences`).
    private struct Entry: Codable {
        let action: String
        let trigger: ShortcutTrigger
    }

    var bindings: [ShortcutAction: ShortcutTrigger] {
        didSet { actions = Self.orderedActions(bindings) }
    }

    /// Порядок вычисляется при настройке один раз, а не для каждого нажатия в системе.
    private(set) var actions: [ShortcutAction]

    private static func orderedActions(_ bindings: [ShortcutAction: ShortcutTrigger]) -> [ShortcutAction] {
        let profiles = bindings.keys.filter {
            if case .profile = $0 { return true }
            return false
        }.sorted { $0.rawValue < $1.rawValue }
        return ShortcutAction.allCases + profiles
    }

    /// Дефолт чистой установки (R5): Toggle Recording — правый ⌘, Cancel Recording — Esc.
    /// Push to Talk и Mouse shortcut пусты — онбординг учит одному жесту, остальное человек
    /// назначает сам, если решит.
    static let `default` = ShortcutBindings(bindings: [
        .toggleRecording: .modifier(keyCode: HotkeyKeyCode.rightCommand),
        .cancelRecording: .combination(keyCode: HotkeyKeyCode.escape, modifiers: 0)
    ])

    init(bindings: [ShortcutAction: ShortcutTrigger]) {
        self.bindings = bindings
        self.actions = Self.orderedActions(bindings)
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var result: [ShortcutAction: ShortcutTrigger] = [:]
        while !container.isAtEnd {
            let entry = try container.decode(Entry.self)
            // Неизвестное действие — например, кейс, добавленный будущей версией приложения
            // и открытый пользователем в текущей, — тихо пропускается: разбор остальных пар
            // не должен зависеть от одной незнакомой строки.
            guard let action = ShortcutAction(rawValue: entry.action) else { continue }
            result[action] = entry.trigger
        }
        self.init(bindings: result)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        // Сортировка по rawValue — не требование формата, а стабильность: без нее порядок
        // пар в JSON плавал бы от запуска к запуску вместе с порядком обхода словаря, что
        // мешает диффу сохранённых настроек при отладке.
        let sortedBindings = bindings.sorted { $0.key.rawValue < $1.key.rawValue }
        for (action, trigger) in sortedBindings {
            try container.encode(Entry(action: action.rawValue, trigger: trigger))
        }
    }
}

/// Переживает ли набор назначений активный Secure Input (R22).
nonisolated extension ShortcutBindings {
    /// `true`, когда среди назначенных триггеров нет ни одного `.combination` с обычной
    /// клавишей. Пока Secure Input держит фокус, тап перестаёт получать `keyDown`/`keyUp`, но
    /// `flagsChanged` продолжают доходить (см. doc-комментарий `SecureInputState`) — поэтому
    /// одиночный модификатор (`.modifier`) переживает Secure Input, а сочетание с обычной
    /// клавишей — нет. Кнопки мыши (`.mouseButton`) сюда же: доходят ли они сквозь Secure Input,
    /// проверяется отдельно (plan.md, задача 7, Research Flag), но не через `keyDown`/`keyUp`,
    /// значит ломает их не то же самое, что комбинацию с клавишей — исключать их из «переживших»
    /// здесь было бы неверно без данных. Пустой набор считается переживающим: ломаться нечему.
    var survivesSecureInput: Bool {
        !bindings.values.contains { trigger in
            if case .combination = trigger { return true }
            return false
        }
    }
}

/// Значимые биты маски `CGEventFlags` — те, что участвуют в сочетании.
///
/// `.maskCommand` (0x100000) | `.maskAlternate` (0x80000) | `.maskControl` (0x40000) |
/// `.maskShift` (0x20000).
///
/// Из сравнения намеренно исключены: `.maskAlphaShift` (caps lock, 0x10000) — состояние
/// переключателя, а не модификатор, который человек держит вместе с сочетанием;
/// `.maskNumericPad` (0x200000) — ставится, когда клавиша с цифровой клавиатуры, и не имеет
/// отношения к тому, какие модификаторы зажаты; `.maskSecondaryFn` (0x800000) — его же ставят
/// стрелки и функциональные клавиши независимо от Fn как отдельного хоткея (см.
/// `HotkeyKeyCode.function`), поэтому учитывать его здесь означало бы, что одно и то же
/// сочетание перестаёт совпадать в зависимости от того, какой клавишей оно было нажато.
/// Device-dependent биты (`HotkeyKeyCode.pressedMask`) тоже не входят — они различают стороны
/// одного модификатора и нужны только ветке `.modifier`.
///
/// Живёт рядом с моделью сочетания, а не у одного из потребителей: этот набор битов —
/// свойство самого понятия «сочетание», и им пользуются трое — сопоставление события
/// (`ShortcutMatchLogic`), отрисовка значка (`KeycapLogic`) и рекордер
/// (`ShortcutRecorderLogic`). Три копии одних и тех же чисел однажды разъедутся, и разойдутся
/// они молча: сборка от этого не падает.
nonisolated enum ShortcutModifiers {
    /// Биты, по которым сравниваются и хранятся комбинации.
    static let significant: UInt64 = 0x100000 | 0x80000 | 0x40000 | 0x20000

    /// Символы модификаторов в порядке, в котором их печатает macOS (⌃ ⌥ ⇧ ⌘). Свой порядок
    /// читался бы как ошибка: человек сверяет подпись с тем, как сочетания выглядят в меню.
    static let symbolsInDisplayOrder: [(mask: UInt64, symbol: String)] = [
        (0x40000, "⌃"),
        (0x80000, "⌥"),
        (0x20000, "⇧"),
        (0x100000, "⌘")
    ]
}

/// Тайминги, завязанные не на дребезг контакта, а на намерение человека.
nonisolated enum ShortcutTiming {
    /// Порог «тап или хват» для мышиного слота (R7): удержание короче него — переключение
    /// записи, дольше — push-to-talk с остановкой на отпускании. Ориентир — окно double-tap
    /// в Magnet (см. research.md, Recommendation).
    ///
    /// Это НЕ то же самое, что `ShortcutStateMachine.chatterWindow` (50 мс): те 50 мс гасят
    /// электрический дребезг контакта при отпускании клавиши — вопрос «отпускание настоящее
    /// или залипание на единицы миллисекунд». Эти 300 мс решают другой вопрос — «человек
    /// коротко щёлкнул или держит кнопку» — и намеренно на порядок больше: щелчок мышью
    /// физически дольше дребезга контакта, и совпадение порогов не нужно и не совпадение,
    /// а два разных явления с близкими, но не равными числами.
    static let tapWindow: TimeInterval = 0.3
}

nonisolated extension ShortcutBindings {
    func conflict(of trigger: ShortcutTrigger, assigningTo slot: ShortcutAction) -> ShortcutAction? {
        for action in actions where action != slot {
            guard let existing = bindings[action], sameTrigger(trigger, existing) else { continue }
            return action
        }
        return nil
    }

    /// Равенство «одно физическое событие», а не побитовое равенство значений `ShortcutTrigger`.
    /// У `.combination` маска модификаторов, снятая с живого события, может нести незначащие
    /// биты (caps lock, цифровая клавиатура, `.maskSecondaryFn` от стрелок — см. doc-комментарий
    /// `ShortcutModifiers.significant`), и сравнивать их в лоб значило бы иногда не увидеть
    /// настоящий конфликт.
    private func sameTrigger(_ lhs: ShortcutTrigger, _ rhs: ShortcutTrigger) -> Bool {
        switch (lhs, rhs) {
        case (.modifier(let lhsCode), .modifier(let rhsCode)):
            return lhsCode == rhsCode
        case (.combination(let lhsCode, let lhsMods), .combination(let rhsCode, let rhsMods)):
            return lhsCode == rhsCode
                && (lhsMods & ShortcutModifiers.significant) == (rhsMods & ShortcutModifiers.significant)
        case (.mouseButton(let lhsNumber), .mouseButton(let rhsNumber)):
            return lhsNumber == rhsNumber
        default:
            return false
        }
    }
}
