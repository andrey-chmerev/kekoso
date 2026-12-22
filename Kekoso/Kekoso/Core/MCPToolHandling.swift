//
//  MCPToolHandling.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Один обработчик группы инструментов MCP — композиция вместо разветвления, тем же приёмом,
/// каким `CompositeModelStore` маршрутизирует по `ModelInstalling` вместо `switch` по семейству
/// модели внутри самого диспетчера (см. её doc-комментарий).
///
/// `MCPToolService` перебирает инжектированный массив `[any MCPToolHandling]` в поисках того,
/// кто отзывается на имя вызванного инструмента, и не хранит внутри себя ни одного имени сам.
/// Восемь инструментов каталога (`MCPTranscriptionTools`, `MCPLibraryTools`,
/// `MCPDestructiveTools` — следующие задачи плана) реализуют этот протокол каждый для своей
/// группы; добавление девятого инструмента правит только новый или существующий обработчик,
/// не диспетчер.
@MainActor
protocol MCPToolHandling {
    /// Отзывается ли этот обработчик на инструмент по имени `tool`.
    func canHandle(tool: String) -> Bool

    /// Диспетчер уже проверил, включён ли MCP. Обработчик проверяет доступ к своим
    /// данным отдельно. Для долгой операции можно вызывать «progress»
    /// столько раз, сколько нужно,
    /// до момента, когда `run` вернёт финальный исход.
    func run(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome
}
