//
//  TextDelivery.swift
//  Kekoso
//

import AppKit
import Foundation

/// Доставка распознанного текста в активное поле ввода чужого приложения.
/// Реализация — `ClipboardPasteDelivery`: буфер обмена как транспорт плюс синтетический ⌘V.
protocol TextDelivery {
    /// Доставляет текст. Ошибку не бросает: любой исход — это `DeliveryOutcome`, потому что
    /// текст к этому моменту уже лежит в истории (R21), и «не доставили» — не авария.
    func deliver(_ text: String, to target: NSRunningApplication?) async -> DeliveryOutcome
}

/// Исход доставки текста.
///
/// Кейса «оставили в буфере» здесь нет намеренно: страховкой при неудачной вставке служит
/// история, а не буфер обмена (решение от 2026-08-17). Транскрипт в буфере не остаётся ни
/// при каком исходе — R20 и AC21b.
enum DeliveryOutcome: Equatable {
    /// Расписка от целевого приложения получена, прежнее содержимое буфера восстановлено.
    case pasted

    /// Вставка не состоялась. Текст уже в истории, буфер приведён в порядок.
    case notDelivered(reason: DeliveryFailure)
}

/// Причина, по которой вставка не состоялась.
enum DeliveryFailure: Equatable {
    /// Курсор не стоит в поле, принимающем текст.
    case noFocusedTextField

    /// Нет права на отправку событий. Это **отдельная** привилегия TCC, не совпадающая с
    /// Accessibility, — `CGPreflightPostEventAccess()`, а не `AXIsProcessTrusted()`.
    case postEventAccessDenied

    /// Целевое приложение так и не запросило текст из буфера за отведённое время.
    case pasteNotAcknowledged

    /// Активен Secure Input — синтетические события до приложения не дойдут.
    case secureInputActive(blamedProcess: String?)
}

/// Что сделать с буфером обмена после вставки.
enum ClipboardRestoreAction: Equatable {
    /// Вернуть снимок прежнего содержимого.
    case restoreSnapshot

    /// Не трогать — за время вставки пользователь положил в буфер своё.
    case leaveUntouched

    /// Очистить: снимка нет, а транскрипт в буфере оставаться не должен.
    case clear
}

/// Чистая логика вставки через буфер обмена — то, где живут все решения, способные
/// тихо подменить данные пользователя. Вынесена из `ClipboardPasteDelivery`, чтобы
/// проверяться тестами без живого `NSPasteboard` и без синтетических событий.
nonisolated enum ClipboardPasteLogic {
    /// Пауза после расписки перед восстановлением: приложения нередко читают буфер не один
    /// раз, и мгновенное восстановление проигрывало бы второму чтению.
    static let quietPeriod: TimeInterval = 0.2

    /// Предел ожидания расписки. По его истечении буфер всё равно приводится в порядок —
    /// транскрипт там не остаётся даже когда вставка не удалась.
    static let restoreTimeout: TimeInterval = 8

    /// Keycode клавиши V в раскладке ANSI. Только запасной вариант: на Dvorak он не тот,
    /// поэтому основной путь — резолв через `UCKeyTranslate` (AC23).
    static let ansiKeyCodeV: CGKeyCode = 0x09

    /// Является ли запрос типа распиской о чтении.
    ///
    /// Расписка — **только** `NSPasteboardTypeString`. Менеджеры буфера обмена и системные
    /// службы опрашивают маркерные и служебные типы, ничего не вставляя; засчитать такой
    /// запрос за расписку значило бы восстановить прежнее содержимое до того, как целевое
    /// приложение вообще дошло до чтения, — то есть вставить пользователю его старый буфер
    /// вместо его слов.
    static func isDeliveryReceipt(type: String) -> Bool {
        type == NSPasteboard.PasteboardType.string.rawValue
    }

    /// Пригоден ли снимок буфера, снятый между двумя замерами `changeCount`.
    ///
    /// Ленивый data provider чужого приложения способен растянуть чтение настолько, что за
    /// это время содержимое буфера успеет смениться. Такой снимок описывает уже не то, что
    /// лежит в буфере, и восстанавливать его нельзя — иначе мы затрём то, что пользователь
    /// скопировал сам.
    static func snapshotIsUsable(changeCountBefore: Int, changeCountAfter: Int) -> Bool {
        changeCountBefore == changeCountAfter
    }

    /// Решение о судьбе буфера после вставки.
    ///
    /// - Parameters:
    ///   - hasSnapshot: удалось ли снять пригодный снимок прежнего содержимого.
    ///   - changeCountAtOurWrite: `changeCount` сразу после нашей публикации текста.
    ///   - currentChangeCount: `changeCount` на момент решения.
    static func restoreAction(
        hasSnapshot: Bool,
        changeCountAtOurWrite: Int,
        currentChangeCount: Int
    ) -> ClipboardRestoreAction {
        // Буфер сменился после нас — значит, писали не мы. Своего пользователь лишиться
        // не должен, и нашего транскрипта там уже нет (AC20).
        guard currentChangeCount == changeCountAtOurWrite else { return .leaveUntouched }
        // Снимка нет — система отказала в чтении прежнего содержимого. Транскрипт в буфере
        // не остаётся ни при какой политике Apple: чистим (R20a, AC21c).
        return hasSnapshot ? .restoreSnapshot : .clear
    }

    /// Принимает ли элемент с такой AX-ролью текст.
    ///
    /// Проверка намеренно разрешительная: перечислены роли, про которые точно известно, что
    /// текста они не принимают. Всё остальное, включая отсутствующую или незнакомую роль,
    /// считается пригодным. Причина в цене ошибок — вставка в нетекстовый элемент безвредна,
    /// а отказ вставить в настоящее поле ломает продукт, и именно так это выглядит в
    /// Electron-приложениях, которые своё дерево доступности выставляют неполно.
    static func acceptsText(role: String?) -> Bool {
        guard let role else { return true }
        let rolesThatNeverAcceptText: Set<String> = [
            "AXButton", "AXMenuItem", "AXMenuBarItem", "AXCheckBox",
            "AXRadioButton", "AXSlider", "AXImage", "AXProgressIndicator"
        ]
        return !rolesThatNeverAcceptText.contains(role)
    }
}

/// Расписка целевого приложения о том, что текст из буфера действительно прочитан.
///
/// Заменяет фиксированную задержку перед восстановлением буфера — приём, который
/// используют VoiceInk (250 мс), Pindrop (500 мс) и Presspeech (400 мс) и который
/// проигрывает гонку под нагрузкой: `changeCount` не меняется от того, что приложение
/// **прочитало** буфер, поэтому проверка по нему пропускает восстановление, и пользователю
/// вставляется прежнее содержимое буфера вместо его слов. У Handy это открытый баг.
nonisolated struct PasteReceipt: Equatable {
    /// Пришла ли расписка — то есть запрашивался ли `NSPasteboardTypeString`.
    private(set) var isAcknowledged = false

    /// Сколько раз буфер опрашивали на другие типы. Это инспекция менеджером буфера, а не
    /// чтение целевым приложением; хранится для диагностики, на решение не влияет.
    private(set) var inspectionCount = 0

    /// Регистрирует запрос типа из буфера. Возвращает `true`, если это расписка.
    @discardableResult
    mutating func registerRequest(forType type: String) -> Bool {
        guard ClipboardPasteLogic.isDeliveryReceipt(type: type) else {
            inspectionCount += 1
            return false
        }
        isAcknowledged = true
        return true
    }
}
