//
//  AppEnvironment+IncomingURLs.swift
//  Kekoso
//

import Foundation

extension AppEnvironment {
    func handleOpenedURLs(_ urls: [URL]) {
        let files = IncomingURLLogic.files(in: urls)
        guard !files.isEmpty else { return }
        pendingFileURLs.append(contentsOf: files)
    }

    /// Сбрасывает очередь ожидающих файлов после того, как `TranscribeView` их приняла.
    func clearPendingFileURLs() {
        pendingFileURLs = []
    }
}
