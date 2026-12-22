//
//  TranscribeService.swift
//  Kekoso
//

import AppKit
import Foundation

/// Отбор поддерживаемых файлов из пачки, пришедшей через пункт Services «Transcribe with
/// Kekoso» (R1, AC3) — вынесено чистой функцией, чтобы проверяться тестом без живого
/// `NSPasteboard` и без запуска собранного приложения.
///
/// Правило то же самое, что и у drop-зоны: `TranscribeViewLogic.isSupported` по расширению
/// из `SupportedMediaTypes` — второй список форматов рядом с уже существующим не заводится.
/// Finder и так не предложит пункт меню на файле, чужом для `NSSendFileTypes` в Info.plist,
/// но пачка выделения может быть смешанной (например, папка среди файлов проходит мимо
/// `NSSendFileTypes`, но её URL всё равно может оказаться на пасборде для некоторых
/// конфигураций Finder) — фильтр здесь остаётся второй, не единственной, линией защиты.
nonisolated enum TranscribeServiceLogic {
    /// `urls` — все файлы, снятые с пасборда сервиса, в порядке выделения в Finder.
    static func supportedFileURLs(
        from urls: [URL],
        extensions: [String] = SupportedMediaTypes.extensions
    ) -> [URL] {
        urls.filter { TranscribeViewLogic.isSupported($0, extensions: extensions) }
    }
}

/// Провайдер пункта Services «Transcribe with Kekoso» (R1, AC3) — регистрируется в
/// `AppDelegate` через `NSApplication.shared.servicesProvider`.
///
/// **Pitfall 14**: селектор без `_` перед первым параметром не находится системой Services
/// («cannot find service provider») — `NSMessage` в `Info.plist` (`performService`) ищет
/// объектив-си селектор `performService:userData:error:`, а его даёт только
/// `performService(_ pboard: …)`, не `performService(pboard: …)`.
///
/// Метод помечен `@objc` явно: неявный мост в Objective-C runtime для методов класса на
/// `NSObject` в этом проекте не включён (Swift 4+ отключил implicit `@objc`-инференс), а
/// без моста Services вызвать метод не сможет — тем же путём, что и с любым другим
/// объективси-селектором.
///
/// Найденные файлы уходят в очередь **тем же путём**, что и «Открыть с помощью»: через
/// `delegate?.application(_:open:)` — единственную точку входа, описанную в doc-комментарии
/// `AppDelegate`. Параллельный путь постановки в очередь здесь не заводится.
final class TranscribeService: NSObject {
    /// `weak`, чтобы не плодить цикл удержания: `AppDelegate` владеет этим провайдером
    /// (см. `applicationDidFinishLaunching`), обратная сильная ссылка сюда не нужна.
    weak var delegate: AppDelegate?

    /// Сигнатура и имена параметров заданы протоколом Services, а не выбором этого файла —
    /// `pboard`/`userData`/`error` совпадают с тем, что описывает `NSMessage` в Info.plist.
    @objc func performService(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        let allURLs = pboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        let supportedURLs = TranscribeServiceLogic.supportedFileURLs(from: allURLs)

        // AC3: несколько выделенных файлов должны попасть в очередь все разом — молчаливый
        // отказ здесь запрещён (см. doc-комментарий типа), если поддерживаемых файлов
        // не нашлось вовсе, Services покажет этот текст пользователю сам.
        guard !supportedURLs.isEmpty else {
            error.pointee = Localized.text("Kekoso doesn't support any of the selected files.") as NSString
            return
        }

        delegate?.application(NSApp, open: supportedURLs)
    }
}
