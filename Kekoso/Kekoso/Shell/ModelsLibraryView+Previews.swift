//
//  ModelsLibraryView+Previews.swift
//  Kekoso
//

import SwiftUI

// Превью и их хранилище-заглушка — отдельным файлом: `ModelsLibraryView.swift` упёрся в предел
// длины линтера, а превью к поведению раздела отношения не имеют.

/// Хранилище-заглушка для превью: отдаёт фиксированный список установленных моделей и
/// ничего больше не умеет — превью карточек не должно по-настоящему качать или удалять файлы.
private struct PreviewModelStore: ModelStore {
    let installed: [ModelDescriptor]

    func installedModels() -> [ModelDescriptor] { installed }
    func download(_ model: ModelDescriptor, progress: @escaping (DownloadProgress) -> Void) async throws {}
    func verify(_ model: ModelDescriptor) throws {}
    func remove(_ model: ModelDescriptor) throws {}
}

/// Один каталог из пяти моделей уже покрывает все состояния карточки (R3, R5, R17, AC7, AC8):
/// активная установленная (бейдж «active», только Remove), установленная не активная (Make
/// active + Remove), не установленная (Download), измеренная и «not measured» шкала, и
/// предупреждение Whisper — видное до установки, у обеих Whisper-моделей ниже они не стоят.
private let previewStore = PreviewModelStore(
    installed: [.parakeetTDTv3Int8Catalogued, .senseVoiceSmallInt8]
)

/// Суммарный вес установленных в превью моделей — превью не должно ходить на реальный диск
/// через `ModelStorage()`, поэтому подставляем то же самое закрытие, что и в тестах.
private let previewLibrarySizeBytes = previewStore.installed
    .reduce(Int64(0)) { $0 + $1.approximateTotalSizeBytes }

#Preview("Models library") {
    ModelsLibraryView(
        store: previewStore,
        activeModelIdentifierProvider: { ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier },
        librarySizeProvider: { previewLibrarySizeBytes }
    )
    .frame(width: 640, height: 900)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Models library — light") {
    ModelsLibraryView(
        store: previewStore,
        activeModelIdentifierProvider: { ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier },
        librarySizeProvider: { previewLibrarySizeBytes }
    )
    .frame(width: 640, height: 900)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.light)
}

/// Превью первой подготовки: `hasPreparedModel` отвечает «нет», а переключение намеренно
/// висит — так видно ровно то, что человек видит первые минуты после нажатия «Make active».
#Preview("Models library — first preparation") {
    ModelsLibraryView(
        store: previewStore,
        activeModelIdentifierProvider: { ModelDescriptor.parakeetTDTv3Int8Catalogued.identifier },
        switchModel: { _ in
            try? await Task.sleep(for: .seconds(600))
            return .switched
        },
        hasPreparedModel: { _ in false },
        librarySizeProvider: { previewLibrarySizeBytes }
    )
    .frame(width: 640, height: 900)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Models library — empty") {
    ModelsLibraryView(
        store: PreviewModelStore(installed: []),
        activeModelIdentifierProvider: { nil },
        librarySizeProvider: { 0 }
    )
    .frame(width: 640, height: 900)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
