//
//  VocabularyDiskNotice.swift
//  Kekoso
//

import SwiftUI

/// Плашка-предупреждение раздела словаря: заголовок, объяснение и действия, которыми человек
/// может на беду ответить.
///
/// Вынесена из `VocabularyView` не только ради лимита файла (это уже третье вынесение подряд —
/// `VocabularyDiskMessages`, `VocabularyEntryRow`, `VocabularyInputField`). Главное — бед у файла
/// сразу три: «не читается целиком», «часть записей не прочиталась» и «повторы по ключу
/// схлопнуты». Все три про одно и то же — про сохранность слов человека, — и выглядеть обязаны
/// одинаково. Скопированный второй раз блок разошёлся бы с первым при первой же правке
/// оформления, и человеку пришлось бы решать, какая из непохожих плашек серьёзнее.
struct VocabularyDiskNotice<Actions: View>: View {
    /// Обе строки приезжают сюда уже переведёнными: заголовок и текст плашки собирают
    /// `VocabularyDiskMessages` и `VocabularyLossMessages` — там же, где решают, о какой
    /// именно беде идёт речь.
    let title: String
    let message: String
    let actions: Actions

    init(title: String, message: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.warning)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KekosoTheme.warning)
            }
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                actions
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }
}

// MARK: - Плашки раздела

/// Плашка «словарь не читается целиком»: раздел в этом состоянии не показывает ни поля ввода,
/// ни панели импорта — писать некуда, и единственное осмысленное действие здесь одно.
///
/// Отдельным типом рядом с двумя другими плашками, а не приватным свойством вьюхи, по той же
/// причине, по которой вынесен сам `VocabularyDiskNotice`: все три беды про сохранность слов
/// человека и обязаны выглядеть и читаться вместе, а не разъезжаться при первой правке.
struct VocabularyUnreadableNotice: View {
    let message: String
    let onReload: () -> Void

    var body: some View {
        VocabularyDiskNotice(title: Localized.text("Vocabulary is unavailable"), message: message) {
            // Файл чинится текстовым редактором, а не приложением, поэтому кнопка перечитывает,
            // а не «восстанавливает»: после ручной правки не должно требоваться перезапуска.
            Button("Try Again", action: onReload)
                .glassButton(emphasis: .prominent)
        }
    }
}

/// Плашки о бедах файла, которые работать со словарём не мешают: часть записей не прочиталась
/// (R29) и повторы по ключу схлопнуты (REV-5).
///
/// Обе новости показываются одновременно, если случились вместе: это разные беды с разной ценой
/// (см. `VocabularyLossLogic.allowsWriting`), и одна не имеет права заслонить другую — человек,
/// прочитавший про схлопнутые повторы, решил бы, что про них и была вся речь, и согласился бы
/// потерять непрочитанные записи заодно.
struct VocabularyFileNotices: View {
    let skippedCount: Int
    let collapsedCount: Int
    let isLossAcknowledged: Bool
    let onReload: () -> Void
    let onAcknowledgeLoss: () -> Void

    var body: some View {
        if skippedCount > 0 {
            lossNotice
        }
        if collapsedCount > 0 {
            duplicateNotice
        }
    }

    /// Плашка о частичной потере. Раздел, в отличие от `VocabularyUnreadableNotice`, не гасит:
    /// словарь прочитан и работать с ним можно — нельзя только незаметно закрепить потерю. Первая
    /// кнопка предлагает не смириться, а починить: человек правит `vocabulary.json` редактором
    /// и перечитывает файл — потеря исчезает, подтверждать нечего. Вторая видна, только пока
    /// запись заблокирована, и означает согласие продолжить без потерянных записей.
    private var lossNotice: some View {
        VocabularyDiskNotice(
            title: VocabularyLossMessages.title,
            message: VocabularyLossMessages.explanation(skippedCount: skippedCount)
        ) {
            Button("Reload File", action: onReload)
                .glassButton(emphasis: .prominent)
            if !isLossAcknowledged {
                Button("Save Anyway", action: onAcknowledgeLoss)
                    .glassButton()
            }
        }
    }

    /// Плашка о схлопнутых повторах. Кнопки согласия здесь нет, и запись не блокируется —
    /// почему именно, разобрано в `VocabularyLossLogic.allowsWriting`. Кнопка одна и та же,
    /// что у потери: беда чинится в редакторе, а приложение только перечитывает файл.
    private var duplicateNotice: some View {
        VocabularyDiskNotice(
            title: VocabularyDuplicateMessages.title,
            message: VocabularyDuplicateMessages.explanation(collapsedCount: collapsedCount)
        ) {
            Button("Reload File", action: onReload)
                .glassButton(emphasis: .prominent)
        }
    }
}

/// Правило, по которому раздел словаря решает судьбу записи на диск при частичной потере.
nonisolated enum VocabularyLossLogic {
    /// Можно ли переписывать файл словаря прямо сейчас.
    ///
    /// Вынесено чистой функцией по той же причине, что `DictationLogic` и `VocabularyViewLogic`:
    /// это решение о сохранности данных человека, и проверяться оно обязано тестом, а не
    /// внимательным чтением вьюхи. Правило простое и жёсткое — пока часть записей не прочиталась
    /// и человек об этом не сказал «понял», `replaceAll` не идёт: он закрепил бы потерю навсегда.
    ///
    /// - Parameters:
    ///   - skippedCount: записи, которых прочитать не удалось вовсе (R29). Только они и
    ///     блокируют запись.
    ///   - collapsedCount: повторы по ключу, схлопнутые при чтении (REV-5). На решение
    ///     **намеренно не влияют**, и параметр здесь ровно затем, чтобы это было написано и
    ///     проверено тестом, а не забыто. Цена другая: перекрытая запись не участвовала в
    ///     диктовке и до схлопывания — `compile` применяет последнюю запись с этим ключом,
    ///     то есть ту же самую, что остаётся после схлопывания. Человек теряет строку в файле,
    ///     о которой ему уже сказано плашкой, а не работающее поведение; запирать за это весь
    ///     раздел до подтверждения значит оглушать одинаково громко в разных по тяжести
    ///     случаях — и приучать закрывать предупреждения не читая.
    ///   - isAcknowledged: человек прочитал плашку о непрочитанных записях и согласился
    ///     продолжить без них.
    static func allowsWriting(skippedCount: Int, collapsedCount: Int, isAcknowledged: Bool) -> Bool {
        skippedCount == 0 || isAcknowledged
    }
}

/// Слова, которыми раздел словаря говорит о частичной потере при чтении (R29).
///
/// Живут рядом со своей плашкой, а не в `VocabularyDiskMessages`: там собраны тексты, которые
/// экран показывает в других местах (подпись у поля ввода, диалог удаления), а эти три строки —
/// содержимое одного конкретного блока и его кнопок, и читать их нужно вместе с ним.
///
/// Почему потеря вообще требует слов, а не только строчки в логе: `VocabularyStore.load()`
/// переживает повреждение отдельной записи (R29) — остальные читаются. Раньше человек видел в
/// списке на запись меньше без единого намёка, правил любое другое слово, и `replaceAll`
/// укладывал урезанный словарь поверх файла. Запись, которую ещё можно было вытащить текстовым
/// редактором, исчезала навсегда — молча.
nonisolated enum VocabularyLossMessages {
    static var title: String { Localized.text("Some words couldn’t be read") }

    /// Число потерянных записей называется вслух: «одну не прочитали» и «не прочитали
    /// двенадцать» — разные новости для человека, который решает, лезть ли в файл редактором.
    static func explanation(skippedCount: Int) -> String {
        let subject = skippedCount == 1
            ? Localized.text("1 entry in vocabulary.json couldn’t be read, so it’s missing from the list below.")
            : Localized.text("""
                \(skippedCount) entries in vocabulary.json couldn’t be read, \
                so they’re missing from the list below.
                """)
        return subject + " " + Localized.text("""
            The file itself is untouched — you can open it in a text editor and rescue them. \
            Saving anything here rewrites the file and drops them for good.
            """)
    }

    /// Отказ записи до подтверждения. Формулируется как «пока не сохранено», а не «не удалось»:
    /// диск в порядке, решение за человеком, и оба выхода названы.
    static var writeBlocked: String {
        Localized.text("""
            Nothing was saved yet. Saving now would drop the entries Kekoso couldn’t read. \
            Rescue them in a text editor and choose Reload File, or choose Save Anyway to \
            continue without them.
            """)
    }
}

/// Слова, которыми раздел словаря говорит о схлопнутых повторах по ключу (REV-5).
///
/// Живут рядом с текстами про частичную потерю намеренно: обе новости про слова, исчезающие не
/// по команде человека, и написаны они обязаны быть в одном тоне. Разница, которую тексты
/// держат порознь, — в том, что делать: непрочитанную запись ещё можно спасти редактором до
/// первой записи на диск, а перекрытую спасать не от чего, она и так не применялась.
///
/// Почему повтор вообще требует слов, а не только строчки в логе (`collapsingDuplicates`):
/// схлопывание происходит на каждом чтении молча, а первая же посторонняя правка зовёт
/// `replaceAll` с уже схлопнутым списком — и перекрытая строка исчезает из файла навсегда.
/// Ровно та асимметрия «лог знает, экран не знает», которую для непрочитанных записей уже
/// признали дефектом.
nonisolated enum VocabularyDuplicateMessages {
    static var title: String { Localized.text("Repeated words were merged") }

    /// Число называется вслух по той же причине, что и у потери: один повтор и двенадцать —
    /// разные новости для человека, решающего, открывать ли файл редактором.
    static func explanation(collapsedCount: Int) -> String {
        let subject = collapsedCount == 1
            ? Localized.text("1 entry in vocabulary.json repeated a word already in the list, so it was merged.")
            : Localized.text("""
                \(collapsedCount) entries in vocabulary.json repeated words already in the list, \
                so they were merged.
                """)
        return subject + " " + Localized.text("""
            Kekoso keeps the last version of each word — the one dictation applies, merged or not. \
            The file is untouched until you save; saving rewrites it without the repeats.
            """)
    }
}
