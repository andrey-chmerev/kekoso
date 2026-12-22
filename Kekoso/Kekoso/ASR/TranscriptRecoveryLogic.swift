//
//  TranscriptRecoveryLogic.swift
//  Kekoso
//

import Foundation

/// Спасение расшифровки, которую модель сорвала.
///
/// **Что именно происходит.** Whisper на одной и той же записи отвечает по-разному от прогона к
/// прогону: декодирование идёт с откатом по температуре, и когда ни одна попытка не проходит его
/// собственные пороги, наружу выходит пустой результат — один сегмент на всю запись, в тексте
/// которого остались только служебные токены (`<|startoftranscript|><|ru|>…`).
///
/// Измерено полем 2026-08-29 на дорожке созвона: из четырёх прогонов **одного и того же файла**
/// два дали пустоту, один — верный русский текст, ещё один — тот же текст, принятый за
/// украинский. Ни язык, ни частота, ни формат, ни времена слов на это не влияли — проверено
/// всеми четырьмя парами. Для человека это выглядело как «звук с компьютера не записался»: в
/// стенограмме созвона вместо пятнадцати секунд речи стояла строка служебных токенов.
///
/// **Почему повтор — правильный ответ.** Раз результат недетерминирован, а вход неизменен,
/// повторный прогон — не костыль, а единственный способ получить то, что модель уже умеет
/// выдавать. Повтор запускается только когда в записи **есть звук**: по карте громкости видно,
/// говорил кто-нибудь или нет, и пустая расшифровка тишины — верный ответ, повторять его незачем.
nonisolated enum TranscriptRecoveryLogic {
    /// Сколько раз всего пробовать распознать одну запись.
    ///
    /// Три: при наблюдаемой доле срывов около половины три попытки оставляют примерно один шанс
    /// из восьми, а четвёртая стоила бы человеку ещё одного полного прогона модели ради выигрыша
    /// в проценты.
    static let maximumAttempts = 3

    /// Громкость, начиная с которой звук считается речью, а не фоном (−40 дБ).
    ///
    /// Заметно выше порога тишины в `HallucinatedSegmentLogic`: там решается «был ли тут звук
    /// вообще», здесь — «стоило ли ждать слов». Шум комнаты и гул вентилятора этот порог не
    /// проходят, и пустая расшифровка такой записи повтора не вызовет.
    static let speechThreshold: Float = 0.01

    /// Сколько должно быть звука, чтобы ждать от модели хоть какого-то текста.
    static let minimumSpeechDuration: TimeInterval = 1

    /// Стоит ли распознать запись ещё раз.
    ///
    /// - Parameters:
    ///   - transcript: что вернула модель на этой попытке.
    ///   - loudness: карта громкости записи.
    ///   - attempt: номер выполненной попытки, начиная с единицы.
    static func shouldRetry(
        transcript: Transcript,
        loudness: AudioLoudnessMap?,
        attempt: Int
    ) -> Bool {
        guard attempt < maximumAttempts, isBlank(transcript) else { return false }
        guard let loudness else { return false }
        return loudness.loudDuration(above: speechThreshold) >= minimumSpeechDuration
    }

    /// Пуста ли расшифровка по существу — то есть не осталось ни одного настоящего слова.
    static func isBlank(_ transcript: Transcript) -> Bool {
        strippedOfSpecialTokens(transcript.text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    /// Убирает служебные токены модели из текста.
    ///
    /// Человеку они не значат ничего, а попадают к нему при каждом сорванном прогоне: в
    /// стенограмме созвона реплика собеседника выглядела как
    /// `<|startoftranscript|><|ru|><|transcribe|><|0.00|><|endoftext|>`. Чистится и то, что
    /// уцелело: даже удачный прогон иногда оставляет одиночный токен в начале.
    static func strippedOfSpecialTokens(_ text: String) -> String {
        var result = ""
        var insideToken = false
        var index = text.startIndex

        while index < text.endIndex {
            let rest = text[index...]
            if !insideToken, rest.hasPrefix("<|") {
                insideToken = true
                index = text.index(index, offsetBy: 2)
                continue
            }
            if insideToken, rest.hasPrefix("|>") {
                insideToken = false
                index = text.index(index, offsetBy: 2)
                continue
            }
            if !insideToken {
                result.append(text[index])
            }
            index = text.index(after: index)
        }
        return result
    }

    /// Расшифровка без служебных токенов — и в тексте, и в сегментах.
    ///
    /// Сегмент, от которого после чистки не осталось ничего, выбрасывается целиком: пустая
    /// реплика в ленте созвона занимает строку и не говорит ничего.
    static func cleaned(_ transcript: Transcript) -> Transcript {
        let segments = transcript.segments.compactMap { segment -> Segment? in
            let text = strippedOfSpecialTokens(segment.text)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Segment(text: text, startTime: segment.startTime, endTime: segment.endTime)
        }
        let text = strippedOfSpecialTokens(transcript.text).trimmingCharacters(in: .whitespacesAndNewlines)

        guard text != transcript.text || segments.count != transcript.segments.count else {
            return transcript
        }
        return Transcript(text: text, segments: segments)
    }
}
