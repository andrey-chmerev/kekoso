//
//  ActiveModelLogic.swift
//  Kekoso
//

import Foundation

/// Разрешение активной модели распознавания (R9, R12) — чистая функция без обращения к
/// `UserDefaults` и диску: решение проверяется тестом, а не наблюдением (follow:
/// `InputSelectionLogic`).
nonisolated enum ActiveModelLogic {
    /// Какую модель считать активной, зная сохранённый идентификатор и список установленных
    /// моделей. Сохранённое значение имеет приоритет над порядком `installed` — если модель с
    /// таким идентификатором установлена, она и возвращается независимо от позиции в списке.
    /// Если сохранённого значения нет, оно не найдено среди установленных (например, каталог
    /// модели удалён между запусками — Edge Case из research.md), возвращается первая
    /// установленная модель. Пустой список установленных моделей даёт `nil` — состояние
    /// «модель не установлена».
    static func resolve(stored: String?, installed: [ModelDescriptor]) -> ModelDescriptor? {
        if let stored, let match = installed.first(where: { $0.identifier == stored }) {
            return match
        }
        return installed.first
    }

    /// Какую модель предложить сделать активной вместо только что удалённой (R12). `installed`
    /// принимается в любом виде — со всё ещё присутствующей `removed` или уже без неё: функция
    /// сама исключает её по идентификатору, так что вызывающей стороне не нужно фильтровать
    /// список заранее. Возвращает первую из оставшихся установленных моделей или `nil`, если
    /// после удаления не осталось ни одной.
    static func replacement(afterRemoving removed: ModelDescriptor, installed: [ModelDescriptor]) -> ModelDescriptor? {
        installed.first(where: { $0.identifier != removed.identifier })
    }
}
