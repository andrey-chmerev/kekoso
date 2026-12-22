//
//  ShortcutStateMachine.swift
//  Kekoso
//

import Foundation

/// Нормализованный вход машины состояний.
///
/// Прежняя машина одного хоткея знала только его, поэтому её вход был безадресным
/// (`hotkeyDown`/`hotkeyUp`). Теперь действий четыре и у каждого своя, независимая от прочих,
/// клавиша или кнопка мыши, поэтому вход обязан называть, какое именно действие сработало —
/// `(ShortcutAction, isPressed)`, как и требует план. `.releaseSettled` — исключение: это не
/// физическое событие, а подтверждение таймера дебаунса (см. `scheduleReleaseCheck` ниже),
/// поэтому у него нет и не может быть направления/действия — таймер один на всю машину,
/// потому что дебаунс сейчас нужен только Push to Talk, а второй одновременной сессии записи
/// в принципе быть не может.
enum ShortcutInput: Equatable {
    /// Назначенная клавиша/кнопка нажата (`true`) или отпущена (`false`).
    case key(action: ShortcutAction, isPressed: Bool)

    /// Окно дребезга после отпускания Push to Talk истекло — отпускание настоящее.
    case releaseSettled
}

/// Что слою тапа сделать по результату разбора события. Смысл кейсов один в один с эффектами
/// прежней машины одного хоткея — набор эффектов не изменился, изменилось только то, что их
/// порождает.
nonisolated enum ShortcutEffect: Equatable {
    /// Начать запись. `session` — токен, которым конвейер отсекает устаревшие завершения.
    /// `action` — чем именно сессия начата (R12): координатор хранит его на весь срок сессии,
    /// чтобы после распознавания решить, нужен ли перевод (`translateDictation`) — машина сама
    /// эту логику не знает и знать не должна, она лишь передаёт действие дальше без интерпретации.
    case start(session: Int, action: ShortcutAction)

    /// Завершить запись сессии `session`.
    case end(session: Int)

    /// Отменить запись сессии `session` без вставки.
    case cancel(session: Int)

    /// Завести таймер подтверждения отпускания на `after` секунд.
    case scheduleReleaseCheck(after: TimeInterval)

    /// Снять таймер подтверждения отпускания — отпускание оказалось дребезгом.
    case cancelReleaseCheck
}

/// Решение машины состояний по одному входу.
nonisolated struct ShortcutOutcome: Equatable {
    /// Что сделать. Пусто — событие распознано, но состояние не меняется.
    let effects: [ShortcutEffect]

    /// Съесть ли событие, не пропуская в активное приложение.
    let consumesEvent: Bool

    static let ignored = ShortcutOutcome(effects: [], consumesEvent: false)
}

/// Машина состояний четырёх независимых действий раздела «Keyboard Shortcuts»: Toggle
/// Recording, Push to Talk, Cancel Recording и мышиный слот.
///
/// Создана взамен прежней машины одного хоткея (plan.md, задача 15) — та хранила режим
/// срабатывания как поле и знала только про одну свою клавишу, поэтому смена режима была
/// операцией над самой машиной (`setMode`). Здесь сопоставление события с действием происходит
/// **снаружи**, в `ShortcutMatchLogic`, по актуальному на тот момент `ShortcutBindings` — сама
/// машина никакой конфигурации не хранит вовсе. Отсюда прямое следствие: смена набора
/// назначений физически не может оборвать идущую запись, потому что менять внутри машины
/// нечего — `isRecording`/`currentSession` не зависят ни от одного поля конфигурации. Это тот
/// же инвариант, что был у старой машины (R9: смена сочетания применяется немедленно), только
/// доказанный на уровень архитектуры выше: не тестом на `setMode`, а отсутствием у машины
/// самой возможности сломать сессию по причине переконфигурации.
///
/// Инварианты старой машины, перенесённые без изменения смысла:
/// - **Токены сессий** — `end`/`cancel` несут номер сессии, конвейер игнорирует завершение
///   чужой (устаревшей) сессии вместо того, чтобы оборвать уже начавшуюся новую.
/// - **Окно дребезга 50 мс** (`chatterWindow`) — у Push to Talk отпускание не завершает запись
///   сразу: машина просит завести таймер и завершает только по `releaseSettled`; если раньше
///   срабатывания таймера пришло новое нажатие, это был дребезг — таймер снимается, запись
///   продолжается той же сессией. Toggle защищён тем же окном иначе: повторное нажатие в
///   пределах `chatterWindow` от последнего принятого попросту игнорируется.
/// - **Клавиша действия съедается всегда** — и нажатие, и отпускание, у Toggle, Push to Talk и
///   мыши: человек назначил её нам, в активное приложение она уходить не должна.
/// - **Cancel — исключение из предыдущего пункта**: съедается только нажатие, и только если
///   в этот момент идёт запись; вне записи и на отпускании событие всегда проходит насквозь —
///   глобально проглоченный Esc сломал бы каждое приложение в системе (ровно так вела себя и
///   старая машина: `EventTapHotkeyMonitor` вообще не превращал `keyUp` клавиши отмены во вход
///   машины, здесь тот же эффект достигается явным правилом внутри `handle`).
/// - **Повторное нажатие при идущей записи не порождает вторую сессию** — обобщено с «своего»
///   действия на любое: если запись уже идёт (неважно, каким действием начата), попытка старта
///   от другого действия просто съедает событие, ничего не меняя.
///
/// Новый инвариант, которого не было (R7, AC5, AC6): **мышиный слот сам решает, тап это или
/// хват**. Нажатие кнопки мыши начинает запись немедленно — человек должен увидеть отклик
/// сразу, а не спустя `ShortcutTiming.tapWindow`. Раннее отпускание (короче порога) — это тап:
/// запись продолжается, второй тап её остановит. Позднее отпускание — хват: запись
/// останавливается на отпускании, как у Push to Talk. Порог сравнивается по переданному извне
/// `timestamp`, а не по системным часам — машина обязана оставаться чистой и проверяемой без
/// ожиданий в тестах. Важно не путать `ShortcutTiming.tapWindow` (300 мс) с `chatterWindow`
/// (50 мс, объявлено ниже): 50 мс гасят электрический дребезг контакта на отпускании клавиши,
/// 300 мс отвечают на другой вопрос — «человек коротко щёлкнул или держит кнопку» — и
/// намеренно на порядок больше; совпадение этих чисел ничего не значило бы и не нужно, это два
/// разных явления.
nonisolated struct ShortcutStateMachine {
    /// Окно дребезга Push to Talk и Toggle: отпускание/повторное нажатие короче него считается
    /// ложным. Значение то же, что было у окна дребезга старой машины одного хоткея — природа
    /// явления не изменилась, изменилось только то, у скольких действий она встречается.
    static let chatterWindow: TimeInterval = 0.05

    /// Идёт ли сейчас запись с точки зрения ввода.
    private(set) var isRecording = false

    /// Токен текущей сессии, `nil` вне записи.
    private(set) var currentSession: Int?

    private var sessionCounter = 0

    /// Какое действие сейчас владеет идущей записью. `nil` вне записи. Нужно, чтобы отпускание
    /// или повторное нажатие «чужого» действия не трогало сессию, начатую другим — Push to
    /// Talk и Toggle, назначенные на разные клавиши, не должны мешать друг другу.
    private var activeAction: ShortcutAction?

    /// Ждём ли подтверждения отпускания Push to Talk (дебаунс).
    private var isReleasePending = false

    /// Момент последнего принятого нажатия Toggle — точка отсчёта для его собственного окна
    /// дребезга. Не сбрасывается вместе с сессией: дребезг может случиться и на включении,
    /// и на выключении, а не только пока запись идёт.
    private var lastAcceptedToggleAt: TimeInterval?

    /// Момент нажатия мыши, от которого отсчитывается «тап или хват» на отпускании.
    private var mousePressedAt: TimeInterval?

    /// Первый клик мыши был тапом — машина ждёт второй клик, который остановит запись.
    private var isMouseAwaitingSecondClick = false

    init() {}

    /// Разбирает один вход и возвращает решение.
    /// - Parameter timestamp: монотонное время события в секундах.
    mutating func handle(_ input: ShortcutInput, at timestamp: TimeInterval) -> ShortcutOutcome {
        switch input {
        case .releaseSettled:
            return handleReleaseSettled()
        case .key(let action, let isPressed):
            switch action {
            case .toggleRecording, .translateDictation, .profile:
                // Полноценная сессия диктовки с переводом проходит той же веткой, что обычный
                // Toggle (R11): общее окно дребезга, общий инвариант «одна сессия за раз» —
                // единственная разница в том, какое действие несёт наружу эффект `.start`.
                return isPressed ? handleToggleDown(action: action, at: timestamp) : handleToggleUp()
            case .pushToTalk:
                return isPressed ? handlePushToTalkDown() : handlePushToTalkUp()
            case .cancelRecording:
                return isPressed ? handleCancelDown() : .ignored
            case .mouse:
                return isPressed ? handleMouseDown(at: timestamp) : handleMouseUp(at: timestamp)
            case .callRecording:
                // Сюда это действие не доходит: монитор разводит его до автомата
                // (`EventTapHotkeyMonitor.respond`), потому что запись созвона идёт параллельно
                // диктовке и сессии здесь не имеет. Ветка существует ради исчерпывающего
                // разбора — и обязана оставаться пустым исходом: любое другое поведение здесь
                // означало бы, что запись созвона начала трогать чужую сессию.
                return .ignored
            }
        }
    }

    // MARK: - Toggle Recording

    /// Общая для `toggleRecording` и `translateDictation` (R11): обе — полноценные сессии
    /// диктовки, включаемые и выключаемые одной и той же клавишей, и делят одно окно дребезга
    /// (`lastAcceptedToggleAt`) — оно физически одно на машину, а не по одному на действие,
    /// потому что вопрос «это дребезг или новое нажатие» один и тот же вне зависимости от того,
    /// какая из двух клавиш его задаёт. `action` — то, каким именно действием нажатие пришло:
    /// решает, что начать (или чем закончить, если сессия уже идёт этим же действием) и что
    /// понести в эффекте `.start`.
    private mutating func handleToggleDown(action: ShortcutAction, at timestamp: TimeInterval) -> ShortcutOutcome {
        if let last = lastAcceptedToggleAt, timestamp - last < Self.chatterWindow {
            return ShortcutOutcome(effects: [], consumesEvent: true)
        }

        if isRecording, activeAction != action {
            // Запись уже идёт, но начата другим действием (в том числе «чужим» напарником —
            // toggleRecording во время перевода и наоборот) — вторая сессия не заводится
            // (обобщённый инвариант «повторное нажатие не порождает вторую сессию»), но
            // клавиша всё равно наша и событие съедается.
            return ShortcutOutcome(effects: [], consumesEvent: true)
        }

        lastAcceptedToggleAt = timestamp
        if isRecording, let session = currentSession {
            finishSession()
            return ShortcutOutcome(effects: [.end(session: session)], consumesEvent: true)
        }
        let session = beginSession(via: action)
        return ShortcutOutcome(effects: [.start(session: session, action: action)], consumesEvent: true)
    }

    private func handleToggleUp() -> ShortcutOutcome {
        // Отпускание в Toggle ничего не решает, но клавиша наша — событие съедается, чтобы
        // не сработать в активном приложении.
        ShortcutOutcome(effects: [], consumesEvent: true)
    }

    // MARK: - Push to Talk

    private mutating func handlePushToTalkDown() -> ShortcutOutcome {
        if isReleasePending, activeAction == .pushToTalk {
            isReleasePending = false
            return ShortcutOutcome(effects: [.cancelReleaseCheck], consumesEvent: true)
        }
        guard !isRecording else {
            return ShortcutOutcome(effects: [], consumesEvent: true)
        }
        let session = beginSession(via: .pushToTalk)
        return ShortcutOutcome(effects: [.start(session: session, action: .pushToTalk)], consumesEvent: true)
    }

    private mutating func handlePushToTalkUp() -> ShortcutOutcome {
        guard isRecording, activeAction == .pushToTalk, !isReleasePending else {
            return ShortcutOutcome(effects: [], consumesEvent: true)
        }
        isReleasePending = true
        return ShortcutOutcome(
            effects: [.scheduleReleaseCheck(after: Self.chatterWindow)],
            consumesEvent: true
        )
    }

    private mutating func handleReleaseSettled() -> ShortcutOutcome {
        guard isReleasePending, let session = currentSession else { return .ignored }
        finishSession()
        return ShortcutOutcome(effects: [.end(session: session)], consumesEvent: false)
    }

    // MARK: - Cancel Recording

    private mutating func handleCancelDown() -> ShortcutOutcome {
        // Съедается только во время записи. Вне записи обязано работать как обычно —
        // глобально проглоченный Esc сломал бы каждое приложение в системе.
        guard isRecording, let session = currentSession else { return .ignored }
        finishSession()
        return ShortcutOutcome(effects: [.cancel(session: session)], consumesEvent: true)
    }

    // MARK: - Мышиный слот

    private mutating func handleMouseDown(at timestamp: TimeInterval) -> ShortcutOutcome {
        if isMouseAwaitingSecondClick {
            // Второй клик завершает «тап-запись» сразу на нажатии, симметрично Toggle: решение
            // не откладывается до отпускания второго клика — реагировать нужно немедленно.
            guard let session = currentSession else { return .ignored }
            isMouseAwaitingSecondClick = false
            finishSession()
            return ShortcutOutcome(effects: [.end(session: session)], consumesEvent: true)
        }
        guard !isRecording else {
            return ShortcutOutcome(effects: [], consumesEvent: true)
        }
        let session = beginSession(via: .mouse)
        mousePressedAt = timestamp
        return ShortcutOutcome(effects: [.start(session: session, action: .mouse)], consumesEvent: true)
    }

    private mutating func handleMouseUp(at timestamp: TimeInterval) -> ShortcutOutcome {
        guard isRecording, activeAction == .mouse, let pressedAt = mousePressedAt, !isMouseAwaitingSecondClick else {
            return ShortcutOutcome(effects: [], consumesEvent: true)
        }
        mousePressedAt = nil

        guard timestamp - pressedAt >= ShortcutTiming.tapWindow else {
            // Тап: запись продолжается, второй клик её остановит.
            isMouseAwaitingSecondClick = true
            return ShortcutOutcome(effects: [], consumesEvent: true)
        }

        // Хват: запись останавливается на отпускании, как у Push to Talk.
        guard let session = currentSession else { return ShortcutOutcome(effects: [], consumesEvent: true) }
        finishSession()
        return ShortcutOutcome(effects: [.end(session: session)], consumesEvent: true)
    }

    // MARK: - Обрыв извне

    /// Безусловно закрывает любую активную сессию, в какой бы фазе машина ни находилась —
    /// включая «жду второй щелчок» (`isMouseAwaitingSecondClick`), где обычный вход
    /// (`handle(.key(action: .mouse, isPressed: false), …)`) намеренно ничего не делает: guard
    /// в `handleMouseUp` там стоит специально, чтобы синтетическое отпускание от дозора не
    /// перепутало «жду второй клик» с настоящим отпусканием (REV-16). Но у страховки
    /// максимальной длительности (`maxMouseGripDuration`/`maxFnPushToTalkDuration`) другая
    /// природа: она не спрашивает машину, что та думает о текущей фазе, а требует закрыть
    /// сессию, потому что истекло время, которое эта фаза вообще не должна была длиться. Без
    /// отдельного безусловного пути страховка проходила бы через тот же вход и тот же guard,
    /// что и периодический дозор, — и никогда не срабатывала бы именно в том состоянии, ради
    /// которого её и заводили (пустой цикл «дозор бьёт по guard'у → guard молчит → дозор бьёт
    /// снова», описанный в REV-16).
    ///
    /// Возвращает эффект `.end`, а не `.cancel`: к моменту, когда сессия провисела дольше
    /// потолка, микрофон уже что-то записал, и у человека, чья запись зависла (а не просто
    /// диктует необычно долго — с точки зрения машины эти два случая неразличимы), выше шанс
    /// хотеть получить надиктованное текстом, чем полностью его потерять. Откат (`.cancel`) был
    /// бы правильным выбором для ошибки, которую нужно отменить, но истечение потолка — не
    /// ошибка распознавания, а исчерпание терпения перед лицом неизвестности; молча выбросить
    /// уже записанное было бы более разрушительным исходом, чем попытаться его вставить.
    /// - Returns: `nil`, если сессии нет вовсе — безвредный no-op. Вызывающий (страховка
    ///   максимальной длительности) не обязан сам проверять `isRecording` перед вызовом.
    mutating func abortActiveSession() -> ShortcutOutcome? {
        guard let session = currentSession else { return nil }
        finishSession()
        return ShortcutOutcome(effects: [.end(session: session)], consumesEvent: false)
    }

    // MARK: - Общее

    private mutating func beginSession(via action: ShortcutAction) -> Int {
        sessionCounter += 1
        currentSession = sessionCounter
        isRecording = true
        activeAction = action
        isReleasePending = false
        isMouseAwaitingSecondClick = false
        mousePressedAt = nil
        return sessionCounter
    }

    private mutating func finishSession() {
        isRecording = false
        currentSession = nil
        activeAction = nil
        isReleasePending = false
        isMouseAwaitingSecondClick = false
        mousePressedAt = nil
    }
}
