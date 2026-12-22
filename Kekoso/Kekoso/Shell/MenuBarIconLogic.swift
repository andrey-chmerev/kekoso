//
//  MenuBarIconLogic.swift
//  Kekoso
//

import CoreGraphics
import Foundation

/// Чистые решения об иконке в строке меню: каким тоном она горит в каждом состоянии
/// конвейера, как называется для VoiceOver и нажимается ли сейчас пункт остановки.
///
/// Вынесено из вью тем же приёмом, что `AppearanceLogic` и `RecordingPanelLogic`: сама
/// отрисовка требует `NSImage` и живой строки меню, а решения — нет, и проверять их надо
/// без того и другого.
///
/// **Почему красный только на записи.** Красный в строке меню человек читает как «меня
/// сейчас слышно» — тот же язык, которым говорят системные индикаторы записи. После
/// отпускания клавиши микрофон уже выключен, и оставить красный значило бы соврать; поэтому
/// у распознавания собственный тон, отличный и от покоя, и от записи.
nonisolated enum MenuBarIconLogic {
    /// Каким тоном рисуется волна.
    enum Tint: Equatable {
        /// Шаблонная картинка: цвет выбирает система под тему строки меню и под выделение.
        case template

        /// Красный `KekosoTheme.recordDot` — идёт запись.
        case recording

        /// Приглушённый тон — запись кончилась, идёт распознавание.
        case processing
    }

    /// Имя ассета с волной из логотипа продукта.
    static let assetName = "MenuBarWave"

    /// Высота картинки в точках. Строка меню — 24 pt (HIG), иконке оставлены поля сверху и
    /// снизу; ширину считает отрисовка, сохраняя пропорции ассета.
    static let height: CGFloat = 18

    static func tint(for state: RecordingState) -> Tint {
        switch state {
        case .idle:
            return .template
        case .recording:
            return .recording
        case .processing:
            return .processing
        }
    }

    /// Подпись для VoiceOver. Иконка кастомная — без явной подписи система прочитала бы имя
    /// ассета; и это единственный канал, по которому состояние доходит до человека, который
    /// не различает цвета.
    static func accessibilityLabel(for state: RecordingState) -> String {
        switch state {
        case .idle:
            return "Kekoso"
        case .recording:
            return Localized.text("Kekoso — recording")
        case .processing:
            return Localized.text("Kekoso — transcribing")
        }
    }

    /// Нажимается ли сейчас пункт остановки записи. Пункт живёт в меню всегда (HIG: состав
    /// меню постоянен, недоступная команда делается неактивной, а не прячется), но
    /// останавливать есть что только во время записи: в фазе распознавания микрофон уже
    /// выключен.
    static func isStopEnabled(for state: RecordingState) -> Bool {
        switch state {
        case .recording: return true
        case .idle, .processing: return false
        }
    }

    // MARK: - Запись созвона

    /// Тон иконки с учётом второго, независимого конвейера — записи созвона.
    ///
    /// Диктовка важнее в отображении не по старшинству, а по времени: она длится секунды и
    /// требует от человека реакции прямо сейчас, а запись созвона идёт час фоном. Если во время
    /// записи созвона человек диктует, иконка обязана показывать диктовку — иначе он не увидит,
    /// что его слышат в поле ввода.
    static func tint(for state: RecordingState, isRecordingCall: Bool) -> Tint {
        // Разбор кейсов, а не `==`: `RecordingState` изолирован главным актором вместе со своим
        // `Equatable`, и сравнение отсюда — предупреждение сегодня и ошибка в шестом языковом
        // режиме. Соседние функции этого файла разбирают состояние по той же причине.
        switch state {
        case .idle:
            return isRecordingCall ? .recording : .template
        case .recording, .processing:
            return tint(for: state)
        }
    }

    /// Подпись для VoiceOver с учётом записи созвона — единственный канал, по которому идущая
    /// запись доходит до человека, не различающего цвета.
    static func accessibilityLabel(for state: RecordingState, isRecordingCall: Bool) -> String {
        switch state {
        case .idle:
            return isRecordingCall ? Localized.text("Kekoso — recording a call") : accessibilityLabel(for: state)
        case .recording, .processing:
            return accessibilityLabel(for: state)
        }
    }

    /// Нажимается ли пункт остановки записи созвона. Пункт живёт в меню всегда (HIG: состав меню
    /// постоянен, недоступная команда делается неактивной, а не прячется).
    static func isStopCallEnabled(isRecordingCall: Bool) -> Bool {
        isRecordingCall
    }
}
