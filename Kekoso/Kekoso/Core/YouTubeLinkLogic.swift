//
//  YouTubeLinkLogic.swift
//  Kekoso
//

import Foundation

/// Единственное место разбора пользовательской ссылки на YouTube-видео — от сырого текста,
/// который человек вставляет в поле, до 11-символьного videoID или конкретной причины, по
/// которой ссылку обработать нельзя (R23 частично, AC20 частично: этот разбор ловит то, что
/// видно уже по самой ссылке — до сети, до того как YouTubeKit вообще узнáет про возрастные
/// ограничения, приватность или регион; те случаи остаются за `YouTubeAudioSourceError`,
/// который срабатывает уже после запроса к серверам YouTube).
///
/// `YouTubeKitAudioSource.videoID(from:)` зовёт `videoID(from:)` отсюда, а не хранит свою копию
/// regexp — вторая независимая копия разбора рано или поздно разъедется с этой (анти-паттерн
/// проекта).
nonisolated enum YouTubeLinkLogic {
    /// Различимый исход разбора: три разные проблемы — три разных текста (Done задачи 21).
    /// Схлопывать их в одно общее «ссылка не подходит» — прямое нарушение требования: пользователь
    /// должен понимать, что именно не так и что делать дальше.
    enum Outcome: Equatable {
        /// Успех — нашёлся конкретный videoID.
        case video(id: String)
        /// Ссылка на плейлист без конкретного видео (`…/playlist?list=…`, без `v=`).
        case playlistWithoutVideo
        /// Хост распознан, но это не YouTube (`vimeo.com`, `example.com`, …).
        case notYouTubeLink
        /// Не URL или URL без хоста — вставленный текст не похож на ссылку вовсе.
        case unrecognized

        /// Текст для показа пользователю (AC20: конкретная причина, а не общая ошибка).
        /// У `.video` текста нет — это успешный исход, а не отказ.
        var message: String? {
            switch self {
            case .video:
                return nil
            case .playlistWithoutVideo:
                return Localized.text("This is a playlist link — paste a link to a specific video instead")
            case .notYouTubeLink:
                return Localized.text("This doesn't look like a YouTube link")
            case .unrecognized:
                return Localized.text("Paste a link to a YouTube video")
            }
        }
    }

    /// Разбирает сырой текст — то, что пользователь вставил в поле, — до всякого обращения к
    /// сети. Пробелы по краям не мешают (частая случайность при вставке из адресной строки).
    static func parse(_ input: String) -> Outcome {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), !host.isEmpty else {
            return .unrecognized
        }
        guard isYouTubeHost(host) else {
            return .notYouTubeLink
        }
        if let id = videoID(fromYouTubeHostURL: url, host: host) {
            return .video(id: id)
        }
        if isPlaylistWithoutVideo(url) {
            return .playlistWithoutVideo
        }
        return .unrecognized
    }

    /// Достаёт 11-символьный videoID из уже готового `URL` с хостом YouTube — то, чем пользуется
    /// `YouTubeKitAudioSource`, у которого на входе не сырой текст, а уже провалидированный
    /// `URL`. Формы: `watch?v=`, `youtu.be/`, `/shorts/`, `/embed/`, `/live/`; `?t=` не мешает.
    /// `nil`, если хост не про YouTube или видео в ссылке не нашлось (включая плейлист без
    /// видео) — за различимым текстом отказа сюда обращается `parse(_:)`, а не этот метод.
    static func videoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), isYouTubeHost(host) else {
            return nil
        }
        return videoID(fromYouTubeHostURL: url, host: host)
    }

    // MARK: - Приватное

    private static func videoID(fromYouTubeHostURL url: URL, host: String) -> String? {
        let pathComponents = url.pathComponents.filter { $0 != "/" }

        if host == "youtu.be" {
            return validated(pathComponents.first)
        }

        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let value = components.queryItems?.first(where: { $0.name == "v" })?.value,
           let id = validated(value) {
            return id
        }
        for marker in ["shorts", "embed", "live"] {
            if let index = pathComponents.firstIndex(of: marker), pathComponents.count > index + 1,
               let id = validated(pathComponents[index + 1]) {
                return id
            }
        }
        return nil
    }

    /// `…/playlist?list=…` без `v=` — раньше схлопывался в общий `.invalidLink` вместе с «не
    /// YouTube» и «мусором» (Done задачи 21 требует различать их).
    private static func isPlaylistWithoutVideo(_ url: URL) -> Bool {
        let pathComponents = url.pathComponents.filter { $0 != "/" }
        guard pathComponents.contains("playlist") else { return false }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.queryItems?.contains(where: { $0.name == "list" }) ?? false
    }

    private static func isYouTubeHost(_ host: String) -> Bool {
        host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    private static func validated(_ candidate: String?) -> String? {
        guard let candidate, candidate.range(of: "^[0-9A-Za-z_-]{11}$", options: .regularExpression) != nil else {
            return nil
        }
        return candidate
    }
}

/// Выбор аудиопотока и подпись строки для задачи-ссылки.
///
/// Отдельно от `YouTubeKitAudioSource`, чтобы решения проверялись тестами без сети: сам выбор
/// itag — это правило продукта, а не деталь библиотеки.
nonisolated enum YouTubeStreamLogic {
    /// Порядок предпочтения аудиодорожек DASH.
    ///
    /// 139 (HE-AAC 48 kbps) впереди 140 (AAC 128 kbps) намеренно: распознавание всё равно
    /// ресемплит звук в 16 кГц моно (видно в логе FluidAudio: `44100.0Hz×2ch → 16000.0Hz×1ch`),
    /// поэтому лишний битрейт до модели не доезжает вовсе, а качать втрое меньше байт по
    /// троттлящему каналу — это минуты разницы на длинном видео.
    ///
    /// 140 остаётся запасным, а не выброшен: у части видео 139 просто нет, и остаться совсем
    /// без дорожки из-за экономии трафика — плохой размен.
    static let preferredITags = [139, 140]

    /// Первый доступный поток из списка предпочтений. Доступность спрашивается замыканием, а
    /// не списком номеров: номер itag у `YouTubeKit.Stream` закрыт (`internal`), наружу пакет
    /// отдаёт только поиск по номеру — списка доступных тегов взять негде.
    ///
    /// `nil` — ни одного предпочтительного потока нет; это не то же самое, что «сеть не
    /// ответила», и вызывающий разводит эти случаи разными ошибками.
    static func firstAvailableITag(where isAvailable: (Int) -> Bool) -> Int? {
        preferredITags.first(where: isAvailable)
    }

    /// Подпись задачи-ссылки в списке: название видео, если оно известно, иначе сама ссылка.
    ///
    /// Название приходит только после обращения к YouTube, то есть его нет в момент постановки
    /// в очередь и нет у задачи, упавшей на извлечении. Ссылка в этих случаях — не заглушка на
    /// безрыбье, а единственное, чем человек может опознать строку.
    ///
    /// Пустое название (`videoDetails.title` у YouTubeKit не `Optional`, а пустая строка при
    /// отсутствии) равносильно отсутствию — показывать пустую строку вместо ссылки нельзя.
    static func title(_ title: String?, fallbackLink url: URL) -> String {
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return url.absoluteString
        }
        return title
    }
}
