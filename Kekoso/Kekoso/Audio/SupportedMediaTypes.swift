//
//  SupportedMediaTypes.swift
//  Kekoso
//

import Foundation
import UniformTypeIdentifiers

/// Список типов файлов для панели выбора и фильтра drop-зоны.
///
/// Типы перечислены конкретно, а не зонтичным `public.audio` / `public.video`:
/// LaunchServices и системные панели предпочитают наиболее узкое совпадение UTI, и
/// зонтичный тип может не показать файл в «Открыть с помощью» (Pitfall 16).
///
/// Расширения собираются по **всем** тегам `.filenameExtension` каждого типа
/// (`utType.tags[.filenameExtension]`), а не через `preferredFilenameExtension`, который
/// отдаёт только одно расширение из нескольких: у `org.xiph.ogg-audio` это `ogg`, `oga`
/// и `opus`, а `preferredFilenameExtension` вернул бы только `ogg`, отвергая `.opus`
/// и `.oga`, хотя macOS их открывает (Pitfall 23).
///
/// Этот список — только для UI (панель, фильтр drop-зоны). Годится ли конкретный файл к
/// распознаванию, решает попытка открытия (`MediaProbe`), а не членство в этом списке:
/// UTType лжёт про декодируемость — `.wma` и `.webm` проходят проверку типа, но не
/// декодируются (Pitfall 3).
nonisolated enum SupportedMediaTypes {
    /// UTI без готовой статической константы в `UniformTypeIdentifiers` — достаются по
    /// идентификатору. Инициализатор возвращает `nil`, только если система не знает такой
    /// UTI; для стандартных типов macOS этого не бывает, но `compactMap` — способ не
    /// заводить принудительное развёртывание там, где оно не нужно (`force_unwrapping`
    /// в проекте — уровень `error`).
    private static let identifierOnlyTypes: [UTType] = [
        "com.apple.m4a-audio",
        "org.xiph.ogg-audio"
    ].compactMap(UTType.init)

    /// Все поддерживаемые UTI: аудио, видео с аудиодорожкой и то, для чего Apple не завела
    /// статической константы.
    static let types: [UTType] = [
        .mp3,
        .mpeg4Audio,
        .quickTimeMovie,
        .mpeg4Movie,
        .wav,
        .aiff
    ] + identifierOnlyTypes + [UTType(filenameExtension: "aac")].compactMap { $0 }

    /// Расширения файлов всех поддерживаемых типов — без повторов, в порядке `types`.
    static var extensions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for type in types {
            for ext in type.tags[.filenameExtension] ?? [] where seen.insert(ext).inserted {
                result.append(ext)
            }
        }
        return result
    }
}
