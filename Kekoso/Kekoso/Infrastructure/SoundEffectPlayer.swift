//
//  SoundEffectPlayer.swift
//  Kekoso
//

import AppKit
import Foundation

/// Момент записи, который приложение обозначает звуком.
///
/// Два, а не один: старт без пары читался бы как «что-то произошло», а не как «микрофон
/// открылся и закрылся». Человек, диктующий не глядя на экран, узнаёт по второму звуку, что
/// его перестали слушать, — без него единственный признак конца записи живёт в панели,
/// которой в видах `mini` и `none` может не быть вовсе.
nonisolated enum SoundEffectCue: Equatable {
    /// Микрофон открылся, запись пошла.
    case start

    /// Запись остановлена, дальше распознавание.
    case stop
}

/// Набор звуков, которым приложение обозначает границы записи.
///
/// Звуки — свои, лежат в бандле (`Resources/Sounds`): системные `Tink`/`Purr` звучат как
/// системное уведомление, а не как открывшийся микрофон, и человек не отличает их от чужих
/// звуков macOS. Файлы короткие (доли секунды, PCM), поэтому весят десятки килобайт и
/// начинают звучать без задержки на декодирование.
///
/// `String`-значения — ключи хранения (`AppPreferences.soundEffects`), переименование кейса
/// задним числом сбрасывает выбор человека на `.simple`.
nonisolated enum SoundEffectStyle: String, CaseIterable, Codable {
    /// Одиночный тап подтверждения — короткий и мягкий.
    case simple

    /// Щелчок интерфейса телефона: у старта и остановки свои варианты одного щелчка.
    case classic

    /// Без звука вовсе.
    case off

    /// Подпись пункта в настройках.
    var title: String {
        switch self {
        case .simple: return Localized.text("Simple")
        case .classic: return Localized.text("Classic")
        case .off: return Localized.text("Off")
        }
    }
}

/// Решения про звук — какой системный звук соответствует стилю и моменту, и что считать
/// допустимой громкостью. Чистые функции: ни одного `NSSound` внутри, поэтому проверяются
/// тестами без звуковой карты и без единого щелчка в наушниках у того, кто гоняет тесты.
nonisolated enum SoundEffectLogic {
    /// Расширение файлов звуков в бандле — одно на все: PCM в AIFF играется без декодирования.
    static let fileExtension = "aiff"

    /// Имя файла звука в `Resources/Sounds`. `nil` — звук не нужен (`.off`).
    ///
    /// У `.classic` старт и остановка — два разных варианта одного щелчка, поэтому их
    /// не спутать. У `.simple` звук один на обе границы: набор и задуман как одна короткая
    /// отметка «щёлкнуло», а не как пара «открылось/закрылось».
    static func resourceName(for style: SoundEffectStyle, cue: SoundEffectCue) -> String? {
        switch (style, cue) {
        case (.off, _): return nil
        case (.simple, _): return "simple-start"
        case (.classic, .start): return "classic-start"
        case (.classic, .stop): return "classic-stop"
        }
    }

    /// Файл звука в бандле. `nil` — либо звук выключен, либо файла в сборке нет (тогда
    /// приложение молчит, а не падает: звук — подсказка, а не условие работы).
    static func soundURL(
        for style: SoundEffectStyle,
        cue: SoundEffectCue,
        bundle: Bundle = .main
    ) -> URL? {
        guard let name = resourceName(for: style, cue: cue) else { return nil }
        return bundle.url(forResource: name, withExtension: fileExtension)
    }

    /// Громкость, приведённая к допустимому диапазону.
    ///
    /// `NSSound.volume` за пределами 0…1 ведёт себя неопределённо, а значение приходит из
    /// `UserDefaults`, где его мог оставить кто угодно (`defaults write`, старая версия,
    /// повреждённый файл настроек).
    static func clampedVolume(_ volume: Double) -> Float {
        Float(min(max(volume, 0), 1))
    }
}

/// Проигрывание звука границ записи — за протоколом, как и всё остальное, что трогает
/// систему: конвейер диктовки (`DictationCoordinator`) не должен знать ни про `NSSound`,
/// ни про то, что звук вообще может быть выключен.
@MainActor
protocol SoundEffectPlaying {
    /// Проигрывает звук момента. Выключенный звук — не ошибка, а штатная тишина.
    func play(_ cue: SoundEffectCue)
}

/// Реализация на `NSSound` поверх файлов бандла.
///
/// Стиль и громкость читаются из настроек **на каждый звук**, а не запоминаются при создании:
/// человек меняет их в разделе Configuration посреди работы приложения, и запомненный снимок
/// означал бы, что новый выбор вступает в силу только после перезапуска.
@MainActor
final class SystemSoundEffectPlayer: SoundEffectPlaying {
    private let preferences: AppPreferences

    /// Загруженные звуки по имени файла. Кеш нужен не ради скорости чтения (файлы крошечные),
    /// а потому что `NSSound`, отпущенный сразу после `play()`, освобождается ARC до конца
    /// воспроизведения и обрывает сам себя на середине.
    private var cache: [String: NSSound] = [:]

    init(preferences: AppPreferences = AppPreferences()) {
        self.preferences = preferences
    }

    func play(_ cue: SoundEffectCue) {
        let style = preferences.soundEffects
        guard let name = SoundEffectLogic.resourceName(for: style, cue: cue),
              let sound = sound(named: name, style: style, cue: cue) else {
            return
        }

        // Предыдущее воспроизведение того же звука могло ещё идти — две записи подряд
        // (короткий тап, потом сразу ещё один) иначе наложились бы сами на себя.
        sound.stop()
        sound.volume = SoundEffectLogic.clampedVolume(preferences.soundEffectVolume)
        sound.play()
    }

    private func sound(named name: String, style: SoundEffectStyle, cue: SoundEffectCue) -> NSSound? {
        if let cached = cache[name] { return cached }
        guard let url = SoundEffectLogic.soundURL(for: style, cue: cue),
              let sound = NSSound(contentsOf: url, byReference: false) else {
            return nil
        }
        cache[name] = sound
        return sound
    }
}

/// Звук приложения, замолкающий на время записи созвона.
///
/// **Почему это понадобилось.** Тап системного звука раньше исключал собственный процесс — ровно
/// затем, чтобы сигналы диктовки не попали в запись созвона. Полем 2026-08-30 выяснилось, что за
/// это исключение платится всей записью: тап не отдаёт **ни одного** буфера, пока на устройстве
/// вывода нет звука, а разбудить его собственным сигналом нельзя — он же нас и исключает.
/// Микрофон сидит в том же агрегате и молчит вместе с ним, поэтому запись начиналась через
/// десятки секунд после нажатия, когда в системе наконец что-нибудь заигрывало.
///
/// Поэтому исключение снято, а обещание «звуков Kekoso в записи нет» держится иначе: пока идёт
/// запись созвона, приложение просто не издаёт звуков. Для человека это то же самое — сигналы
/// начала и конца диктовки он в эти минуты не услышит, — а запись за это получает мгновенный
/// старт вместо потерянного начала разговора.
@MainActor
final class CallAwareSoundEffectPlayer: SoundEffectPlaying {
    private let wrapped: SoundEffectPlaying

    /// Идёт ли запись созвона. Ставится при сборке её конвейера
    /// (`AppEnvironment.assembleCallRecording`): звук существует в графе раньше записи, и
    /// спросить о ней в момент создания ещё некого.
    var isCallRecording: () -> Bool = { false }

    init(wrapped: SoundEffectPlaying) {
        self.wrapped = wrapped
    }

    func play(_ cue: SoundEffectCue) {
        guard !isCallRecording() else { return }
        wrapped.play(cue)
    }
}

/// Тишина — для тестов и для сборок, где звук не нужен вовсе.
@MainActor
final class SilentSoundEffectPlayer: SoundEffectPlaying {
    /// `nonisolated` — этот плеер стоит значением по умолчанию у `DictationCoordinator.init`,
    /// а дефолт параметра вычисляется в контексте вызывающего, который на главном акторе
    /// быть не обязан. Создавать тишину можно откуда угодно: у неё нет состояния.
    nonisolated init() {}

    func play(_ cue: SoundEffectCue) {}
}
