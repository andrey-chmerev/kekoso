import Foundation

/// Принимаем только локальные файлы. Ссылки из браузера не должны запускать обработку.
nonisolated enum IncomingURLLogic {
    static func files(in urls: [URL]) -> [URL] {
        urls.filter(\.isFileURL)
    }
}
