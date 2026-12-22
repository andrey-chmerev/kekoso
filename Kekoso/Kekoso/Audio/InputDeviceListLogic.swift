//
//  InputDeviceListLogic.swift
//  Kekoso
//

import Foundation

/// Группа устройств в списке выбора входа — «Microphones» отдельно от «Virtual devices».
///
/// Пустая секция намеренно не конструируется: `Picker` рисует её как пустую строку-артефакт,
/// а не как ничего, поэтому фильтрация происходит на уровне `InputDeviceListLogic.sections`,
/// а не во вью.
struct InputDeviceSection: Equatable {
    let title: String
    let devices: [AudioInputDevice]
}

/// Логика представления списка устройств ввода — общая для онбординга и настроек, чтобы оба
/// экрана показывали один и тот же список одинаково, а не расходились в мелочах.
nonisolated enum InputDeviceListLogic {
    /// Заголовок пункта «System default» с именем фактически разрешённого устройства в скобках.
    ///
    /// Показывает не абстрактное «системное значение», а конкретное имя — так пользователь
    /// видит результат авто-разрешения (R3), не открывая системные настройки отдельно. Если
    /// разрешить не во что (устройств нет вовсе), скобки с именем не показываются: пустые
    /// скобки читались бы как поломка, а не как «устройств нет».
    static func systemDefaultTitle(resolving devices: [AudioInputDevice]) -> String {
        guard let resolved = AudioDeviceLogic.systemDefault(among: devices) else {
            return Localized.text("System default")
        }
        return Localized.text("System default (\(resolved.name))")
    }

    /// Секции списка: физические устройства, затем виртуальные — отдельной группой, но никогда
    /// не выбираемые автоматически (R12). Порядок групп фиксирован: физические выше, потому что
    /// это тот выбор, который нужен пользователю в подавляющем большинстве случаев.
    ///
    /// Устройство с неизвестным транспортом (`transportType == 0`, ручное создание в тестах и
    /// превью) относится к физическим: спрятать настоящий микрофон в такой ситуации хуже, чем
    /// по ошибке показать его как обычное устройство.
    static func sections(from devices: [AudioInputDevice]) -> [InputDeviceSection] {
        let physical = devices.filter { !$0.isVirtual }
        let virtual = devices.filter(\.isVirtual)

        var sections: [InputDeviceSection] = []
        if !physical.isEmpty {
            sections.append(InputDeviceSection(title: Localized.text("Microphones"), devices: physical))
        }
        if !virtual.isEmpty {
            sections.append(InputDeviceSection(title: Localized.text("Virtual devices"), devices: virtual))
        }
        return sections
    }

    /// Текст для случая, когда устройств ввода в системе нет вовсе (AC11). Пустой список без
    /// объяснения читается как поломка приложения, а не как состояние системы, поэтому вместо
    /// пустого `Picker` нужен явный текст с подсказкой, куда идти чинить.
    static var emptyStateText: String {
        Localized.text("""
            No microphones found. Connect a microphone or check System Settings → Sound → Input.
            """)
    }
}
