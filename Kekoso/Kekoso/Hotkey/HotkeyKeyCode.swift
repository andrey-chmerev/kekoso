//
//  HotkeyKeyCode.swift
//  Kekoso
//

import Foundation

/// Keycode'ы клавиш, участвующих в хоткее, и разбор их состояния.
///
/// Различать левый и правый модификатор по маске флагов невозможно — `.maskCommand`
/// одинакова для обоих. Различает только keyCode, поэтому именно он, а не маска, лежит
/// в основе конфигурации хоткея. По той же причине факт «нажат или отпущен» читается не
/// из `.maskCommand` (при зажатом втором ⌘ она осталась бы взведённой на отпускании
/// первого), а из device-dependent битов `IOLLEvent.h`, где у каждой стороны свой бит.
nonisolated enum HotkeyKeyCode {
    /// Правый Command — хоткей по умолчанию.
    static let rightCommand = 0x36

    /// Левый Command. Именно его посылает слой вставки, поэтому хоткеем он допустим, но
    /// нежелателен — от самоперехвата в этом случае спасает только метка события.
    static let leftCommand = 0x37

    /// Левый Shift.
    static let leftShift = 0x38

    /// Правый Shift.
    static let rightShift = 0x3C

    /// Левый Option.
    static let leftOption = 0x3A

    /// Правый Option.
    static let rightOption = 0x3D

    /// Левый Control.
    static let leftControl = 0x3B

    /// Правый Control.
    static let rightControl = 0x3E

    /// Клавиша Fn. Флаг `.maskSecondaryFn` ставят также стрелки и F1–F12, поэтому режим
    /// определяется по keyCode, а не по флагу.
    static let function = 0x3F

    /// Esc — отмена записи.
    static let escape = 0x35

    /// Клавиши, которые допустимо назначить хоткеем.
    static let supported = [
        rightCommand, leftCommand,
        leftShift, rightShift,
        leftOption, rightOption,
        leftControl, rightControl,
        function
    ]

    /// Device-dependent бит из `IOKit/hidsystem/IOLLEvent.h`, взведённый, пока клавиша
    /// физически удерживается. Для Fn отдельного бита нет — используется `.maskSecondaryFn`.
    ///
    /// Значения сверены с заголовком SDK (`grep NX_DEVICE
    /// $(xcrun --show-sdk-path)/usr/include/IOKit/hidsystem/IOLLEvent.h`) 24.08.2026 —
    /// совпадают с тем, что записано в коде ниже, расхождений нет.
    static func pressedMask(forKeyCode keyCode: Int) -> UInt64? {
        switch keyCode {
        case rightCommand:
            return 0x00000010   // NX_DEVICERCMDKEYMASK
        case leftCommand:
            return 0x00000008   // NX_DEVICELCMDKEYMASK
        case leftShift:
            return 0x00000002   // NX_DEVICELSHIFTKEYMASK
        case rightShift:
            return 0x00000004   // NX_DEVICERSHIFTKEYMASK
        case leftOption:
            return 0x00000020   // NX_DEVICELALTKEYMASK
        case rightOption:
            return 0x00000040   // NX_DEVICERALTKEYMASK
        case leftControl:
            return 0x00000001   // NX_DEVICELCTLKEYMASK
        case rightControl:
            return 0x00002000   // NX_DEVICERCTLKEYMASK
        case function:
            return 0x00800000   // NX_SECONDARYFNMASK
        default:
            return nil
        }
    }

    /// Удерживается ли клавиша `keyCode` при данном наборе флагов события `flagsChanged`.
    static func isPressed(keyCode: Int, rawFlags: UInt64) -> Bool {
        guard let mask = pressedMask(forKeyCode: keyCode) else { return false }
        return rawFlags & mask != 0
    }

    /// Имена модификаторов и Esc — единственных клавиш, чьё имя допустимо писать в лог.
    private static let displayNames: [Int: String] = [
        rightCommand: "right Command",
        leftCommand: "left Command",
        leftShift: "left Shift",
        rightShift: "right Shift",
        leftOption: "left Option",
        rightOption: "right Option",
        leftControl: "left Control",
        rightControl: "right Control",
        function: "Fn",
        escape: "Esc"
    ]

    /// Человекочитаемое имя клавиши. В лог попадает только оно и никогда — сырой keycode:
    /// поток keycode'ов глобального тапа это часть того, что пользователь набирал, и в
    /// продукте с обещанием приватности такому в логах не место. Клавиша при этом остаётся
    /// поддерживаемой — отсутствие в таблице означает «не даём имя», а не «не работает».
    static func displayName(forKeyCode keyCode: Int) -> String {
        displayNames[keyCode] ?? "key"
    }
}
