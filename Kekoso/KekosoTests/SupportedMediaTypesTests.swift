//
//  SupportedMediaTypesTests.swift
//  KekosoTests
//

import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Kekoso

/// Тесты списка поддерживаемых типов файлов (`SupportedMediaTypes`), на котором стоят панель
/// выбора и фильтр drop-зоны.
@Suite("Поддерживаемые типы файлов (SupportedMediaTypes)")
struct SupportedMediaTypesTests {
    // MARK: - Конкретные типы, а не зонтичные

    @Test("список содержит все семь конкретных UTI из спецификации")
    func containsAllSpecifiedIdentifiers() {
        let identifiers = Set(SupportedMediaTypes.types.map(\.identifier))

        #expect(identifiers.isSuperset(of: [
            "public.mp3",
            "com.apple.m4a-audio",
            "public.mpeg-4-audio",
            "com.apple.quicktime-movie",
            "public.mpeg-4",
            "com.microsoft.waveform-audio",
            "public.aiff-audio",
            "org.xiph.ogg-audio"
        ]))
    }

    @Test("список не содержит зонтичный public.audio")
    func doesNotContainUmbrellaAudioType() {
        // Pitfall 16: зонтичный тип не гарантирует появления в «Открыть с помощью» —
        // список обязан перечислять конкретные форматы.
        #expect(!SupportedMediaTypes.types.contains(.audio))
    }

    @Test("список не содержит зонтичный public.movie")
    func doesNotContainUmbrellaMovieType() {
        #expect(!SupportedMediaTypes.types.contains(.movie))
    }

    // MARK: - Расширения собираются по всем тегам, не по preferredFilenameExtension

    @Test("у org.xiph.ogg-audio расширения — ogg, oga и opus, а не только ogg")
    func oggAudioExtensionsIncludeOgaAndOpus() {
        // Pitfall 23: preferredFilenameExtension отдал бы только "ogg".
        let extensions = Set(SupportedMediaTypes.extensions)

        #expect(extensions.isSuperset(of: ["ogg", "oga", "opus"]))
    }

    @Test("расширение opus не теряется, хотя preferredFilenameExtension его не вернул бы")
    func opusExtensionIsPresent() {
        let oggType = SupportedMediaTypes.types.first { $0.identifier == "org.xiph.ogg-audio" }

        #expect(oggType?.preferredFilenameExtension != "opus")
        #expect(SupportedMediaTypes.extensions.contains("opus"))
    }

    @Test("m4a входит в список расширений")
    func containsM4aExtension() {
        #expect(SupportedMediaTypes.extensions.contains("m4a"))
    }

    @Test("mp3, wav, aiff и aac входят в список расширений")
    func containsCoreAudioExtensions() {
        let extensions = Set(SupportedMediaTypes.extensions)

        #expect(extensions.isSuperset(of: ["mp3", "wav", "aiff", "aac"]))
    }

    @Test("mov входит в список расширений (quicktime-movie)")
    func containsMovExtension() {
        #expect(SupportedMediaTypes.extensions.contains("mov"))
    }

    @Test("mp4 входит в список расширений ровно один раз, хотя даёт его два типа")
    func mp4ExtensionIsNotDuplicated() {
        // public.mpeg-4-audio и public.mpeg-4 оба дают "mp4" — список расширений
        // предназначен для UI и не должен показывать дубликаты.
        let occurrences = SupportedMediaTypes.extensions.filter { $0 == "mp4" }.count

        #expect(occurrences == 1)
    }

    @Test("список расширений вообще не содержит повторов")
    func extensionsHaveNoDuplicatesAtAll() {
        let extensions = SupportedMediaTypes.extensions

        #expect(extensions.count == Set(extensions).count)
    }

    @Test("список расширений не пуст")
    func extensionsAreNotEmpty() {
        #expect(!SupportedMediaTypes.extensions.isEmpty)
    }
}
