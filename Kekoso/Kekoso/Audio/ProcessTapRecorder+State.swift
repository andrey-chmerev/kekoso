//
//  ProcessTapRecorder+State.swift
//  Kekoso
//

import AudioToolbox
import CoreAudio
import Foundation
import os

/// Состояние одной идущей записи созвона.
///
/// Отдельным файлом от самого рекордера: там живёт жизненный цикл записи — сборка тапа,
/// агрегата и их снос, — и держать рядом ещё и описание состояния значит смешивать «что мы
/// делаем» с «чем мы при этом владеем».
nonisolated extension ProcessTapRecorder {
    /// Всё, что живо, пока идёт одна запись. Класс, а не структура: поля дописываются по ходу
    /// (файлы дорожек, идентификатор ввода-вывода), и копия состояния здесь была бы источником
    /// расхождения между тем, что мы сносим, и тем, что реально поднято.
    ///
    /// `@unchecked Sendable`: состояние пересекает границы потоков (аудиопоток решает «пора
    /// проверить», очередь жизненного цикла проверяет), и защищает его дисциплина вызовов, а не
    /// система типов — все изменения полей идут с `lifecycleQueue`, а то, что читает аудиопоток,
    /// живёт под собственным замком (`ioState`, `TrackWriter.hasFailed`).
    final class ActiveRecording: @unchecked Sendable {
        let session: CallRecordingSession

        /// Пути дорожек, полученные от хранилища записей.
        let trackURL: (RecordingTrack) -> URL
        var resources: ProcessTapResources
        var outputUID: String
        /// Читается и меняется на `ioQueue`. Поздние буферы старого устройства могут прийти
        /// даже после того, как HAL принял его удаление и началась запись с нового.
        var enabledIO: UUID?
        var trackURLs: [RecordingTrack: URL] = [:]

        /// Сколько заняли этапы подъёма записи — тап, агрегат, ввод-вывод.
        ///
        /// Заполняется один раз на старте и читается один раз при первом сэмпле: вместе с
        /// временем до него это вся раскладка ожидания, которую человек чувствует как «запись
        /// начинается долго».
        var startupPhases: [TranscriptionTimingLogic.Phase] = []

        /// Сколько занял подъём целиком — от входа в `start` до возврата из него.
        var startupElapsed: Duration = .zero

        /// Сколько раз подряд пересобирали агрегат без успеха. Обнуляется удачной пересборкой:
        /// три переключения наушников за час — нормальная жизнь, а не признак поломки.
        var rebuildAttempts = 0

        /// Слушатель смены устройства вывода. Снимается до сноса записи — иначе колбэк придёт
        /// на уже освобождённое состояние.
        var outputListener: AudioObjectPropertyListenerBlock?

        /// Файлы дорожек. Пустой словарь — запись ещё не началась или уже закрыта.
        var writers: [RecordingTrack: TrackWriter] = [:]

        /// Состояние, к которому обращается поток ввода-вывода: наблюдение за тишиной и время
        /// последней проверки диска. Под замком, потому что колбэк Core Audio исполняется на
        /// своём потоке, а читают его и владелец записи тоже.
        let ioState = OSAllocatedUnfairLock(initialState: RecordingIOState())

        init(
            session: CallRecordingSession,
            trackURL: @escaping (RecordingTrack) -> URL,
            resources: ProcessTapResources,
            outputUID: String
        ) {
            self.session = session
            self.trackURL = trackURL
            self.resources = resources
            self.outputUID = outputUID
        }
    }
}

/// Состояние, к которому обращается поток ввода-вывода записи.
///
/// Отдельным типом на уровне файла, а не вложенным в `ActiveRecording`: три уровня вложенности
/// читаются хуже, чем одно имя рядом.
nonisolated struct RecordingIOState {
    var silenceWatch = SystemAudioSilenceWatch()
    var lastStorageCheck = Date()

    /// Когда пришёл первый сэмпл. `nil` — ввод-вывод ещё не отдал ни одного.
    ///
    /// Это, а не момент нажатия, и есть настоящее начало записи: между вызовом
    /// `AudioDeviceStart` и первым буфером Core Audio поднимает устройство, и на
    /// Bluetooth-гарнитуре это занимает секунды (`CallRecordingLogic.noticeableStartDelay`).
    var firstBufferAt: Date?
}
