//
//  ASREngine.swift
//  Kekoso
//

import Foundation

/// Один сегмент расшифровки. Пилот использует только текст; поля с таймкодами
/// зарезервированы на будущее (см. Task 13, Acceptance AC15) и пока не
/// заполняются реализацией `FluidAudioASREngine`.
///
/// `nonisolated`: чистый value-тип без побочных эффектов, создаётся внутри
/// `FluidAudioASREngine` (actor, не MainActor) — без явного `nonisolated`
/// синхронное конструирование из фоновой изоляции требовало бы `await`
/// (проект собирается с `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`).
nonisolated struct Segment: Sendable, Equatable {
    let text: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    var speaker: Int?

    init(text: String, startTime: TimeInterval = 0, endTime: TimeInterval = 0) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
    }
}

/// Результат распознавания речи.
///
/// `nonisolated` по той же причине, что и `Segment`: конструируется внутри
/// `FluidAudioASREngine` (actor, не MainActor).
nonisolated struct Transcript: Sendable, Equatable {
    let text: String
    let segments: [Segment]

    init(text: String, segments: [Segment] = []) {
        self.text = text
        self.segments = segments
    }
}

/// Ошибки движка распознавания речи.
///
/// `nonisolated`: бросается изнутри `FluidAudioASREngine` (actor, не MainActor).
nonisolated enum ASREngineError: Error, Equatable {
    /// `transcribe` вызван до успешного завершения `prepare()`.
    case notPrepared

    /// `prepare()` не смог загрузить/скомпилировать модель. `reason` — диагностика
    /// исходной ошибки библиотеки распознавания для логов.
    case prepareFailed(String)

    /// Распознавание завершилось ошибкой уже после успешного `prepare()`.
    case transcriptionFailed(String)
}

extension ASREngineError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .notPrepared:
            return Localized.text("ASR engine is not prepared. Call prepare() before transcribe().")
        case .prepareFailed(let reason):
            return Localized.text("ASR engine failed to prepare: \(reason)")
        case .transcriptionFailed(let reason):
            return Localized.text("ASR transcription failed: \(reason)")
        }
    }
}

/// Абстракция движка распознавания речи.
///
/// Введена сразу, с единственной реализацией (`FluidAudioASREngine`) — осознанное
/// решение проекта [DEC-001]: модель Parakeet TDT v3 подтверждённо слаба на
/// смешанной русско-английской речи, и абстракция — путь отступления на Whisper,
/// если пилот провалится. Стоимость такого решения — один файл (этот).
///
/// `Sendable`: движок вызывается из фоновой работы (захват+распознавание вне
/// главного потока), поэтому конформящие типы обязаны быть безопасны для
/// передачи между потоками — см. `FluidAudioASREngine` (actor).
///
/// `nonisolated` — по той же причине, что и у `Segment`/`Transcript` выше, но цена ошибки
/// здесь другая. Проект собирается с `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, поэтому
/// протокол без этой пометки изолируется главным актором, а вместе с ним — и **инициализаторы**
/// конформящих акторов (`init` выводит изоляцию из конформанса). Тогда `ASREngineFactory.make`
/// — синхронная `nonisolated` функция — конструирует движок в обход главного актора, компилятор
/// сообщает об этом лишь предупреждением («call to main actor-isolated initializer in a
/// synchronous nonisolated context»), а в рантайме смена активной модели падает с
/// `EXC_BAD_ACCESS`, если путь до фабрики хоть раз ушёл с главного актора (так и было:
/// `switchModel` доходил до фабрики через `nonisolated`-замыкание из `ModelsLibraryView`).
/// Движки — акторы, изоляция главным актором им не нужна вовсе.
nonisolated protocol ASREngine: Sendable {
    /// `true` после успешного завершения `prepare()`, пока движок не выгружен.
    /// Не `async`, чтобы UI мог синхронно проверить готовность (например, для
    /// индикатора в меню-баре) — реализации обязаны обеспечить потокобезопасность
    /// геттера сами (движок вызывается из actor/фоновой очереди).
    var isReady: Bool { get }

    /// Прогревает движок: загружает модель и выполняет холостой прогон, чтобы
    /// не платить за компиляцию CoreML (секунды) во время первой диктовки
    /// пользователя.
    func prepare() async throws

    /// Распознаёт речь в сэмплах `samples` (моно, 16 кГц, Float32) — как есть,
    /// без ручного разбора WAV/PCM: ручной парсинг буферов даёт мусор и пустые
    /// расшифровки при внешне успешной загрузке моделей.
    ///
    /// - Parameter language: необязательная подсказка языка для конкретной
    ///   реализации (например, фильтрация токенов по алфавиту).
    /// - Throws: `ASREngineError.notPrepared`, если вызван до `prepare()`.
    func transcribe(_ samples: [Float], language: ASRLanguage?) async throws -> Transcript

    /// Выгружает модель из памяти и сбрасывает `isReady` в `false` (R11 — явная точка выгрузки
    /// при переключении активной модели).
    ///
    /// **Требование без дефолтной реализации — намеренно.** Дефолтная пустышка в расширении
    /// протокола уже один раз дорого обошлась: `SenseVoiceASREngine` молча получил её вместо
    /// настоящей выгрузки, и `switchModel(to:)` держал в памяти два CoreML-движка разом —
    /// ровно то, ради предотвращения чего порядок «выгрузить прежний, потом поднять новый»
    /// и выбран (пик до 1.5 ГБ). Компилятор — единственный, кто может гарантировать, что
    /// следующий движок не забудет освободить свои сотни мегабайт: забывчивость здесь не
    /// падает и не видна в тестах, она просто съедает память пользователя.
    ///
    /// Идемпотентен: повторный вызов и вызов до `prepare()` — не ошибка.
    func unload() async
}

/// Потокобезопасный флаг готовности движка.
///
/// Заведён один на все реализации `ASREngine`: `isReady` объявлен неопциональным и **не**
/// `async`, чтобы интерфейс мог спросить готовность синхронно (индикатор в меню-баре), — а
/// движки при этом акторы, и читать их изолированное состояние без `await` нельзя. Состояние
/// поэтому живёт в отдельном объекте с ручной синхронизацией: осознанный точечный
/// `nonisolated`, а не общая небезопасность.
///
/// Раньше этот класс был скопирован дословно в три файла движков — одинаковая примитивная
/// синхронизация в трёх местах означает три места, где её можно починить по-разному.
nonisolated final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false

    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            storage = newValue
        }
    }
}
