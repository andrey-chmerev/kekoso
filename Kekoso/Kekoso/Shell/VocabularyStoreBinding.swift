//
//  VocabularyStoreBinding.swift
//  Kekoso
//

import Foundation

/// Мост между экраном словаря и хранилищем на диске.
///
/// Отдельным файлом, потому что это не часть экрана, а способ его подключить: сам
/// `VocabularyView` знает только про два замыкания — «прочитать» и «записать», — и именно
/// поэтому он превьюшится и тестируется без диска. Здесь же собрана вся правда о том, что
/// стоит за этими замыканиями в рабочем приложении.
extension VocabularyView {
    /// Хранилище передаётся **обязательно**, без значения по умолчанию. Соблазн написать
    /// `store: VocabularyStoring? = try? VocabularyStore()` велик и опасен: такой умолчательный
    /// параметр создавал бы настоящее хранилище в каждом месте, где его забыли передать —
    /// в превью Xcode и в тест-хосте тоже, — и словарь разработчика читался бы и
    /// перезаписывался прогоном тестов. `AppEnvironment` ровно ради этого держит создание
    /// хранилища под флагом `isSyntheticRun`; умолчание здесь обошло бы флаг молча.
    init(
        store: VocabularyStoring?,
        onVocabularyChanged: @escaping () -> Void = {}
    ) {
        self.init(
            // Дубли по `matchKey` схлопываются правилом `compile` (REV-5): иначе список
            // показывал бы две строки там, где диктовка применяет одну.
            load: { try Self.loadCollapsing(from: store) },
            save: { entries in
                guard let store else { throw VocabularyStoreError.baseDirectoryUnavailable }
                try store.replaceAll(entries)
            },
            // Одна и та же склейка «слить одну запись/удалить её → записать → сообщить»
            // (Core/VocabularyEditor.swift, Task 21, R10) для добавления и удаления —
            // без второй реализации того же `VocabularyLogic.merge`.
            editor: VocabularyEditor(store: store, onVocabularyChanged: onVocabularyChanged),
            onVocabularyChanged: onVocabularyChanged
        )
    }
    /// Чтение словаря со схлопыванием дублей по `matchKey` (REV-5).
    ///
    /// Схлопывание стоит на пути чтения, а не в хранилище: хранилище обязано возвращать то,
    /// что лежит в файле, иначе `skippedCount` перестанет означать «потеряно при разборе».
    /// Правило то же, что применяет `VocabularyLogic.compile`, — иначе список показывал бы
    /// две строки там, где диктовка применяет одну, и правка «первой» выглядела бы успешной,
    /// не меняя ничего.
    ///
    /// Число схлопнутых записей едет наверх вместе со словарём, а не остаётся в логе: перекрытая
    /// строка исчезает из файла на первой же посторонней правке (`replaceAll` пишет уже
    /// схлопнутый список), и человек, который об этом не знал, узнать уже не сможет. Ровно та же
    /// причина, по которой рядом едет `skippedCount`, — экран обязан сказать о потере до того,
    /// как она станет окончательной.
    static func loadCollapsing(from store: VocabularyStoring?) throws -> VocabularyLoad {
        guard let store else { throw VocabularyStoreError.baseDirectoryUnavailable }
        let loaded = try store.load()
        let collapse = VocabularyLogic.duplicateCollapse(of: loaded.entries)
        return VocabularyLoad(
            entries: collapse.entries,
            skippedCount: loaded.skippedCount,
            collapsedCount: collapse.collapsedCount
        )
    }
}

/// Разбор результата чтения для экрана: обе новости — записи и потери — плюс отказ диска,
/// превращённый в текст. Здесь, а не в `VocabularyView`, по той же причине, по которой здесь
/// живёт `loadCollapsing(from:)`: экран знает только про замыкание «прочитать», а что значит
/// его бросок — правда этого файла.
extension VocabularyView {
    /// Разобранный результат чтения словаря — общая точка правды для первого чтения
    /// (`VocabularyView.init`, до первого кадра) и для всех последующих (`reload()`), чтобы
    /// они не разъехались в трактовке отказа диска.
    struct LoadedVocabulary {
        var entries: [VocabularyEntry] = []
        var skippedCount = 0
        var collapsedCount = 0
        var loadFailure: String?
    }

    /// Читает словарь, превращая бросок диска в видимое человеку состояние «читать нечем»
    /// (см. `VocabularyView.loadFailure`), а не в пустой список: пустой список неотличим от
    /// честного «словарь пуст», и человек с непрочитанным файлом принял бы одно за другое.
    static func loaded(by load: () throws -> VocabularyLoad) -> LoadedVocabulary {
        do {
            let loaded = try load()
            return LoadedVocabulary(
                entries: loaded.entries,
                skippedCount: loaded.skippedCount,
                collapsedCount: loaded.collapsedCount
            )
        } catch {
            return LoadedVocabulary(loadFailure: VocabularyDiskMessages.loadFailureMessage(for: error))
        }
    }
}
