//
//  VocabularyPostProcessor.swift
//  Kekoso
//

import Foundation

/// Постобработка распознанного текста словарём пользователя.
///
/// Держит **снимок** скомпилированного словаря и ничего не компилирует в `process`:
/// построить паттерн дорого, применить — дёшево, а `process` стоит на горячем пути диктовки
/// и зовётся на каждую фразу (R30). Компиляция происходит ровно в двух местах — при создании
/// и в `reload(entries:)`.
///
/// Смена словаря — подмена снимка целиком, а не правка на месте. Пользователь может
/// импортировать словарь, пока идёт диктовка; в этот момент к тексту обязан примениться либо
/// старый словарь, либо новый, но не наполовину обновлённый — иначе одна фраза получит часть
/// замен из одного словаря и часть из другого, и объяснить пользователю такой результат
/// нечем. `VocabularyLogic.CompiledVocabulary` для этого и сделан неизменяемым значением:
/// достаточно атомарно подменить ссылку.
///
/// `nonisolated final class … @unchecked Sendable` с `NSLock` — форма, заданная изоляцией,
/// а не вкусом. `TextPostProcessing.process` — нонизолированное требование, а при
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` класс по умолчанию изолирован на главном
/// акторе и такое требование не удовлетворит. Замок нужен не от фоновой очереди (единственный
/// сегодняшний вызов `process` живёт в `@MainActor`-координаторе), а от того, что `reload`
/// зовут с экрана словаря, пока снимок может читаться. `Mutex` из `Synchronization` тут
/// недоступен: `MACOSX_DEPLOYMENT_TARGET = 14.0`. Образец — `LockedFlag` в `ASR/ASREngine.swift`.
nonisolated final class VocabularyPostProcessor: TextPostProcessing, @unchecked Sendable {
    private let lock = NSLock()

    /// Текущий снимок. `nil` означает ровно одно: применять нечего — словарь пуст или в нём
    /// нет ни одной валидной записи. Отказа компиляции этот `nil` не обозначает, такого
    /// состояния у `VocabularyLogic.compile` нет (см. его документацию).
    private var vocabulary: VocabularyLogic.CompiledVocabulary?

    init(entries: [VocabularyEntry] = []) {
        vocabulary = VocabularyLogic.compile(entries)
    }

    /// Заменяет словарь целиком. Именно целиком: старые записи не доживают до следующей
    /// фразы, потому что экран словаря и импорт всегда отдают полное состояние (R28).
    func reload(entries: [VocabularyEntry]) {
        let compiled = VocabularyLogic.compile(entries)
        lock.lock()
        defer { lock.unlock() }
        vocabulary = compiled
    }

    func process(_ text: String) -> String {
        lock.lock()
        let snapshot = vocabulary
        lock.unlock()

        // Пустой словарь возвращает текст **дословно**, а не нормализованным: этот процессор
        // отвечает за замены, а не за пробелы. Пользователь, не заведший ни одной записи,
        // обязан получить ровно то, что отдал предыдущий процессор цепочки (R28, AC20).
        guard let snapshot else { return text }

        return VocabularyLogic.apply(snapshot, to: text)
    }
}

/// Цепочка постобработчиков: применяет переданные процессоры по порядку, слева направо.
///
/// Порядок — часть контракта, а не деталь сборки. Нормализация пробелов обязана идти **до**
/// словаря: паттерн многословной записи не находит «super» + неразрывный пробел + «whisper»
/// (research.md, Pitfall 9). Сегодня `VocabularyLogic.apply` защищается от этого сам, нормализуя
/// текст перед сопоставлением, — но это его внутренняя страховка, а не разрешение собирать
/// цепочку в произвольном порядке: любой следующий процессор, работающий с текстом как есть,
/// на перевёрнутой цепочке сломается молча.
///
/// Тип отдельный, а не метод у координатора: `DictationCoordinator` принимает
/// `TextPostProcessing` параметром и не должен знать, один там процессор или пять.
nonisolated struct CompositeTextPostProcessor: TextPostProcessing {
    private let processors: [any TextPostProcessing]

    init(_ processors: [any TextPostProcessing]) {
        self.processors = processors
    }

    func process(_ text: String) -> String {
        processors.reduce(text) { result, processor in processor.process(result) }
    }
}
