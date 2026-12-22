//
//  FileTranscriberFactoryTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Проверяет, что каждой записи каталога достаётся свой файловый транскрайбер — без весов на
/// диске: конструкторы модель не грузят, это делает первый вызов `transcribe`.
///
/// Тест-близнец `ASREngineFactoryTests`, и он же — страховка от возврата прежнего поведения,
/// когда файлы и записи созвонов распознавал Parakeet v3 при любом выборе человека.
@Suite("Фабрика файловых транскрайберов (FileTranscriberFactory)")
struct FileTranscriberFactoryTests {
    private func makeStorage() -> ModelStorage {
        let baseDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileTranscriberFactoryTests-\(UUID().uuidString)", isDirectory: true)
        return ModelStorage(baseDirectory: baseDirectory)
    }

    @Test("Каждое семейство каталога получает свой транскрайбер")
    func everyFamilyGetsItsTranscriber() {
        let storage = makeStorage()

        #expect(FileTranscriberFactory.make(for: .parakeetTDTv3Int8Catalogued, storage: storage)
            is FluidAudioFileTranscriber)
        #expect(FileTranscriberFactory.make(for: .parakeetTdtCtc110m, storage: storage)
            is FluidAudioFileTranscriber)
        #expect(FileTranscriberFactory.make(for: .whisperLargeV3Turbo, storage: storage)
            is WhisperKitFileTranscriber)
        #expect(FileTranscriberFactory.make(for: .whisperSmall, storage: storage)
            is WhisperKitFileTranscriber)
        #expect(FileTranscriberFactory.make(for: .senseVoiceSmallInt8, storage: storage)
            is SenseVoiceFileTranscriber)
    }

    @Test("Обе модели Parakeet получают транскрайберы с разными версиями модели")
    func parakeetVersionsDiffer() async throws {
        let storage = makeStorage()

        let v3 = try #require(
            FileTranscriberFactory.make(for: .parakeetTDTv3Int8Catalogued, storage: storage)
                as? FluidAudioFileTranscriber
        )
        let ctc = try #require(
            FileTranscriberFactory.make(for: .parakeetTdtCtc110m, storage: storage)
                as? FluidAudioFileTranscriber
        )

        // Версия — не косметика: у TDT-CTC 110M другое число слоёв декодера, и с состоянием
        // от v3 CoreML отвергает его по форме. Именно так эта модель падала на диктовке.
        let v3Version = await v3.versionIdentifierForTesting
        let ctcVersion = await ctc.versionIdentifierForTesting
        #expect(v3Version != ctcVersion)
    }
}
