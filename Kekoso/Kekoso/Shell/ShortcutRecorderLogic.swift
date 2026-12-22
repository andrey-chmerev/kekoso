//
//  ShortcutRecorderLogic.swift
//  Kekoso
//

import Foundation

/// Правила рекордера сочетаний — поля записи в разделе настроек `Keyboard Shortcuts`, где
/// человек нажимает физическую комбинацию и она становится назначением одного из четырёх
/// слотов (`ShortcutAction`). Вынесено в чистый `nonisolated enum` по тому же принципу, что
/// `ShortcutMatchLogic`: рекордер решает ту же категорию вопросов — «что это за сочетание» —
/// что и матчинг во время работы хоткея, только на входе не `CGEvent` глобального тапа, а
/// локальный `NSEvent`-монитор окна настроек (см. research.md → Architecture → «Раздел
/// настроек»); `ShortcutRecorderView`, которая будет держать этот монитор, — вне этой задачи,
/// здесь только решения, проверяемые тестами без единого живого окна.
nonisolated enum ShortcutRecorderLogic {

    // MARK: - Вход и исход записи

    /// Событие, которое рекордер увидел за время записи одного слота.
    ///
    /// Пять форм, а не поток сырых типов `NSEvent`, потому что часть решений вызывающий обязан
    /// принять раньше, чем событие доберётся сюда: клавиши Esc (0x35) и Backspace/Delete (0x33)
    /// перехватываются им как отдельные команды, а не как кандидаты на `keyDown` — иначе Esc
    /// пришлось бы одновременно и отменять запись, и претендовать на назначение себя самого,
    /// что бессмысленно (Esc и так по умолчанию висит на Cancel Recording, см. `.escape`).
    enum RecorderInput: Equatable {
        /// Обычная клавиша нажата — `keyDown` с текущей маской модификаторов. Фиксирует
        /// комбинацию немедленно, на самом нажатии, не дожидаясь отпускания: у обычных клавиш
        /// (в отличие от модификаторов) есть авто-повтор, и ждать `keyUp` только продлевало бы
        /// запись без всякой пользы — решение принято уже в момент прихода этого события.
        case keyDown(keyCode: Int, modifiers: UInt64)

        /// Модификатор отпущен — `flagsChanged`, переход «нажат → не нажат» для конкретной
        /// стороны (`HotkeyKeyCode`). Отдельного «модификатор нажат» на входе нет: само по
        /// себе нажатие ничего не решает — решает то, пришёл ли `keyDown` до отпускания, а это
        /// уже забота `RecorderState.handle` ниже, а не отдельного случая входа.
        case modifierReleased(keyCode: Int)

        /// Кнопка мыши нажата — `otherMouseDown`, включая левую (0) и правую (1): что именно
        /// с ними делать, решает `handle`, а не вызывающий, чтобы причина отказа
        /// формулировалась в одном месте, а не дублировалась на стороне UI.
        case mouseDown(button: Int)

        /// Esc. HIG называет его отменой текущего действия, а не значением, которое можно
        /// назначить, — так что назначить Esc через рекордер нельзя в принципе. Это осознанно:
        /// Esc и так по умолчанию висит на Cancel Recording (R5), а вернуть его туда, если слот
        /// переназначили или очистили, можно кнопкой возврата к дефолту (↺ у пустого слота
        /// в `ShortcutRecorderView`), а не повторной попыткой «записать» Esc в рекордере.
        case escape

        /// Backspace/Delete — снять текущее назначение слота, оставив его пустым.
        case clear
    }

    /// Что рекордер решил сделать с этим `RecorderInput`.
    enum RecorderOutcome: Equatable {
        /// Слот получает новый триггер.
        case assign(ShortcutTrigger)
        /// Запись отменена, прежнее значение слота не тронуто.
        case cancel
        /// Слот освобождён.
        case clear
        /// Ничего не назначено — причина рассчитана на человека в интерфейсе, не на лог.
        case reject(String)
    }

    /// Состояние одной сессии записи. `ShortcutRecorderView` создаёт новый экземпляр на каждое
    /// открытие рекордера (`@State`) — жизненный цикл структуры и есть жизненный цикл сессии,
    /// отдельного метода вроде `reset()` не нужно.
    struct RecorderState {
        /// Исход, на котором сессия уже «устоялась» — первый успешный `.assign`. Дальнейшие
        /// вызовы `handle` в той же сессии просто повторяют его, а не пересчитывают заново.
        ///
        /// Это и есть то самое «минимальное состояние снаружи», о котором просит задача: без
        /// него отпускание модификатора, участвовавшего в уже зафиксированной по `keyDown`
        /// комбинации (нажали ⌥, нажали Space — фиксация уже произошла на `keyDown` — потом
        /// физически отпустили ⌥), пришло бы в `handle` вторым событием и по правилам
        /// «отпускание без предшествующего `keyDown`» переопределило бы решение на голый
        /// `.modifier(⌥)` — то есть между нажатием и отпусканием клавиша была, а решение всё
        /// равно откатилось бы к «клавиши не было». Хранить это через отдельный флаг
        /// «видели ли `keyDown` с начала сессии» и явно проверять его при каждом
        /// `.modifierReleased` пришлось бы сделать в любом случае — запоминание уже готового
        /// исхода даёт то же самое проще: раз решение принято, повторные события в той же
        /// сессии его не трогают.
        ///
        /// `.reject` сюда намеренно не попадает: отказ обязан оставлять слот в режиме записи,
        /// чтобы человек мог тут же нажать другое сочетание, а не заморозить рекордер на первой
        /// неудачной попытке (например, случайном левом клике в мышином слоте).
        private var settled: RecorderOutcome?

        init() {}

        /// Разбирает одно событие записи в исход. Слот (`ShortcutAction`) и текущий набор
        /// назначений передаются на каждый вызов, а не хранятся в состоянии, — назначения
        /// могли не поменяться за время одной короткой сессии записи, но передавать их
        /// параметром честнее, чем предполагать это.
        mutating func handle(
            _ input: RecorderInput,
            slot: ShortcutAction,
            bindings: ShortcutBindings
        ) -> RecorderOutcome {
            if let settled { return settled }

            let outcome = Self.resolve(input, slot: slot, bindings: bindings)
            if case .assign = outcome {
                settled = outcome
            }
            return outcome
        }

        private static func resolve(
            _ input: RecorderInput,
            slot: ShortcutAction,
            bindings: ShortcutBindings
        ) -> RecorderOutcome {
            switch input {
            case .escape:
                return .cancel

            case .clear:
                return .clear

            case .keyDown(let keyCode, let modifiers):
                guard slot != .mouse else {
                    return .reject(Localized.text("Mouse shortcut takes a mouse button, not a keyboard key."))
                }
                let masked = modifiers & ShortcutModifiers.significant
                return ShortcutRecorderLogic.outcome(
                    assigning: .combination(keyCode: keyCode, modifiers: masked),
                    slot: slot,
                    bindings: bindings
                )

            case .modifierReleased(let keyCode):
                guard slot != .mouse else {
                    return .reject(Localized.text("Mouse shortcut takes a mouse button, not a keyboard key."))
                }
                return ShortcutRecorderLogic.outcome(
                    assigning: .modifier(keyCode: keyCode),
                    slot: slot,
                    bindings: bindings
                )

            case .mouseDown(let button):
                guard slot == .mouse else {
                    return .reject(Localized.text("This shortcut takes a keyboard key, not a mouse button."))
                }
                guard button >= 2 else {
                    return .reject(
                        Localized.text("Left and right clicks stay with your Mac — pick another mouse button.")
                    )
                }
                return ShortcutRecorderLogic.outcome(
                    assigning: .mouseButton(number: button),
                    slot: slot,
                    bindings: bindings
                )
            }
        }
    }

    // MARK: - Разбор исхода назначения

    /// `.assign(trigger)`, если сочетание свободно, иначе `.reject` с именем занявшего
    /// действия — единственное место, где формулируется текст конфликта, чтобы `RecorderState`
    /// не дублировал его на три случая входа (клавиша, модификатор, мышь).
    private static func outcome(
        assigning trigger: ShortcutTrigger,
        slot: ShortcutAction,
        bindings: ShortcutBindings
    ) -> RecorderOutcome {
        if case .profile = slot {
            guard case .combination(_, let modifiers) = trigger, modifiers & ShortcutModifiers.significant != 0 else {
                return .reject(Localized.text("Use a modifier and a key."))
            }
        }
        if let owner = conflict(of: trigger, with: bindings, assigningTo: slot) {
            return .reject(Localized.text("\(displayName(for: trigger)) is already set to \(title(for: owner))."))
        }
        return .assign(trigger)
    }

    // MARK: - Конфликты

    /// Действие, уже занимающее `trigger`, если оно есть. `nil`, если сочетание свободно или
    /// уже назначено именно слоту `slot` — переназначение слота тем же значением не конфликт
    /// с самим собой. Правило без исключений (R10): одно сочетание — одно действие, будь то
    /// пара Toggle/Cancel или любая другая; ни один слот не выведен из проверки.
    static func conflict(
        of trigger: ShortcutTrigger,
        with bindings: ShortcutBindings,
        assigningTo slot: ShortcutAction
    ) -> ShortcutAction? {
        bindings.conflict(of: trigger, assigningTo: slot)
    }

    // MARK: - Предупреждения

    /// Честное предупреждение под назначенным сочетанием — `nil`, если предупреждать не о чем.
    /// Три случая предупреждают, каждый по своей причине; всё остальное (правый модификатор
    /// в одиночку, кнопка мыши) молчит, и здесь молчание и означает «работает без оговорок».
    static func warning(for trigger: ShortcutTrigger) -> String? {
        switch trigger {
        case .combination:
            // Комбинация «модификаторы + клавиша» идёт через `keyDown`/`keyUp`; Secure Input
            // (поля пароля) их не пропускает вовсе, пока `flagsChanged` продолжают доходить —
            // поэтому предупреждение получает любая комбинация с обычной клавишей, а одиночный
            // модификатор его не получает (см. doc-комментарий `ShortcutBindings.survivesSecureInput`).
            return Localized.text("""
                This shortcut won't fire in password fields — macOS hides keystrokes from \
                every app, including Kekoso, while Secure Input is on.
                """)

        case .modifier(let keyCode) where keyCode == HotkeyKeyCode.function:
            // Pitfall #6/#7 research.md: Fn — аппаратный сигнал, уникальный для встроенной
            // клавиатуры Mac, и даже на ней система готова перехватить его первой, если
            // «Press 🌐 key to» не стоит в «Do Nothing».
            return Localized.text("""
                Fn is a signal only Apple's built-in keyboard sends — most external keyboards \
                won't trigger it at all. In System Settings → Keyboard, set “Press 🌐 key to” \
                to “Do Nothing”, or macOS takes the key before Kekoso sees it.
                """)

        case .modifier(let keyCode) where keyCode == HotkeyKeyCode.leftCommand:
            // Тот же факт и тот же текст, что уже выведен для клавиши хоткея в
            // `ConfigurationLogic.keyWarning` (Kekoso сам нажимает левый ⌘ при вставке) —
            // заводить второй текст под тот же факт значило бы дать двум формулировкам
            // разъехаться со временем.
            return ConfigurationLogic.keyWarning(for: keyCode)

        default:
            return nil
        }
    }

    // MARK: - Подписи

    /// Короткая английская подпись сочетания для интерфейса — `Right ⌘`, `⌥Space`, `Mouse 4`.
    /// Не переиспользует `HotkeyKeyCode.displayName(forKeyCode:)`: тот пишет длинные слова
    /// специально под лог («right Command» — единственное, что правилу приватности можно туда
    /// пустить), а здесь — короткая подпись под глаз в настройках; один и тот же факт, две
    /// разные аудитории с разными требованиями к формату.
    static func displayName(for trigger: ShortcutTrigger) -> String {
        switch trigger {
        case .modifier(let keyCode):
            return modifierSymbol(for: keyCode)
        case .combination(let keyCode, let modifiers):
            return modifierChain(for: modifiers) + keyLabel(for: keyCode)
        case .mouseButton(let number):
            return Localized.text("Mouse \(number)")
        }
    }

    /// Имя действия для сообщений интерфейса — сейчас нужно только `conflict`-сообщению
    /// в `outcome(assigning:slot:bindings:)`. Не вынесено в публичный API: второй вызывающий
    /// (например, сама секция настроек) появится отдельной задачей — заводить его здесь заранее
    /// без второго применения значило бы гадать про API, которого ещё нет (YAGNI).
    private static func title(for action: ShortcutAction) -> String {
        switch action {
        case .toggleRecording: return Localized.text("Toggle Recording")
        case .cancelRecording: return Localized.text("Cancel Recording")
        case .pushToTalk: return Localized.text("Push to Talk")
        case .mouse: return Localized.text("Mouse shortcut")
        case .translateDictation: return Localized.text("Translate Dictation")
        case .callRecording: return Localized.text("Call Recording")
        case .profile: return Localized.text("Dictation mode")
        }
    }

    /// Символ одиночного модификатора со стороной — Fn стороны не имеет, у него один физический
    /// экземпляр клавиши.
    private static func modifierSymbol(for keyCode: Int) -> String {
        switch keyCode {
        case HotkeyKeyCode.rightCommand: return Localized.text("Right ⌘")
        case HotkeyKeyCode.leftCommand: return Localized.text("Left ⌘")
        case HotkeyKeyCode.rightShift: return Localized.text("Right ⇧")
        case HotkeyKeyCode.leftShift: return Localized.text("Left ⇧")
        case HotkeyKeyCode.rightOption: return Localized.text("Right ⌥")
        case HotkeyKeyCode.leftOption: return Localized.text("Left ⌥")
        case HotkeyKeyCode.rightControl: return Localized.text("Right ⌃")
        case HotkeyKeyCode.leftControl: return Localized.text("Left ⌃")
        case HotkeyKeyCode.function: return "Fn"
        default: return Localized.text("Key \(keyCode)")
        }
    }

    /// Цепочка символов модификаторов комбинации в каноническом порядке HIG (⌃⌥⇧⌘) — сторону
    /// `.combination` не хранит (маска `CGEventFlags` её не различает, см. doc-комментарий
    /// `ShortcutTrigger.combination`), поэтому символы всегда общие, без «Left»/«Right».
    private static func modifierChain(for modifiers: UInt64) -> String {
        ShortcutModifiers.symbolsInDisplayOrder
            .filter { modifiers & $0.mask != 0 }
            .map(\.symbol)
            .joined()
    }

    /// Подпись обычной клавиши комбинации. Таблица покрывает буквы, цифры, пунктуацию и
    /// служебные клавиши стандартной ANSI-раскладки US — той же, на которой заданы сами
    /// virtual keycode (они привязаны к физическому положению клавиши, а не к раскладке).
    /// Строки интерфейса приложения в принципе только английские (см. CLAUDE.md), так что
    /// показывать английские имена клавиш — не упрощение под раскладку, а то же самое решение,
    /// что уже принято для всего остального текста в приложении. Незнакомый keycode получает
    /// номер, а не молчание: в отличие от `HotkeyKeyCode.displayName` (тот прячет клавишу из
    /// лога намеренно), это подпись в самих настройках — то же самое, что человек только что
    /// нажал у себя на глазах, скрывать её от него нечего.
    private static func keyLabel(for keyCode: Int) -> String {
        KeycapLogic.keyName(forKeyCode: keyCode)
    }
}
