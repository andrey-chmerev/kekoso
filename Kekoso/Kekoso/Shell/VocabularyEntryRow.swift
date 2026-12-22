//
//  VocabularyEntryRow.swift
//  Kekoso
//

import SwiftUI

/// Раскладка колонок словаря. Общая для строки и для заголовка над списком: заголовок,
/// разъехавшийся со строками на пару пунктов, перестаёт быть заголовком колонок и
/// превращается в две подписи неизвестно к чему.
nonisolated enum VocabularyRowLayout {
    static let columnSpacing: CGFloat = 10
    static let arrowWidth: CGFloat = 16

    /// Ширина блока действий: два стеклянных кружка `GlassIconLabel` (18 pt значок плюс
    /// 8 pt поля с каждой стороны) и промежуток между ними.
    static let actionsWidth: CGFloat = 34 * 2 + 4

    /// Поля карточки строки. Заголовок колонок берёт их же по горизонтали.
    static let padding: CGFloat = 16
}

/// Заголовок колонок над списком словаря.
///
/// Существует затем, чтобы разницу между термином и парой не пришлось объяснять словами.
/// Термин и пара — не два разных вида записи: термин **и есть** пара, у которой замена
/// подставляется самим словом (`VocabularyLogic.compile`). Поэтому и показываются они
/// одинаково — «что услышит Kekoso» слева, «что окажется в тексте» справа, — а разница
/// становится видна структурно: у термина слева то же слово в другом регистре, у пары —
/// другое слово. Бейджа «term» здесь больше нет: он был жаргоном, который сам требовал
/// расшифровки.
struct VocabularyColumnHeader: View {
    var body: some View {
        HStack(spacing: VocabularyRowLayout.columnSpacing) {
            Text("Kekoso hears")
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer()
                .frame(width: VocabularyRowLayout.arrowWidth)
            Text("You get")
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer()
                .frame(width: VocabularyRowLayout.actionsWidth)
        }
        .font(.system(size: 11))
        .foregroundStyle(KekosoTheme.textTertiary)
        .padding(.horizontal, VocabularyRowLayout.padding)
    }
}

/// Строка списка словаря: показ записи и правка её на месте.
///
/// Отдельным типом, а не вложенным `@ViewBuilder`, по двум причинам. Первая — размер:
/// экран словаря делает много всего (ввод, импорт, состояния диска), и строка со своей
/// правкой утягивала его за пределы принятых в проекте 500 строк на файл. Вторая важнее:
/// строка не должна знать, откуда берётся черновик правки и куда уходит удаление.
/// Она получает две привязки и четыре действия — и остаётся превьюшимой в одиночку.
struct VocabularyEntryRow: View {
    let entry: VocabularyEntry

    /// Открыта ли эта строка на правку. Решает владелец списка: одновременно правится
    /// ровно одна запись, и знать об этом строка сама не может.
    let isEditing: Bool

    /// Черновик правки. Копия полей записи, а не сама запись: пока человек печатает,
    /// в словаре обязана лежать прежняя версия — иначе отменённая правка уже стёрла бы
    /// старое значение, а незаконченное искомое участвовало бы в замене на живой диктовке.
    @Binding var draftWord: String
    @Binding var draftReplacement: String

    let onEdit: () -> Void
    let onDelete: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isEditing {
                editorFields
            } else {
                summary
            }
        }
        .padding(VocabularyRowLayout.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        // `highlighted` — «эта строка сейчас в работе», ровно тот же язык, что у выбранной
        // зоны приёма в Transcribe; своя вторая обводка означала бы «активно» дважды.
        .kekosoBlock(highlighted: isEditing)
    }

    /// Обе половины записи в том же виде, в каком их посчитает живая диктовка: строка зовёт
    /// `VocabularyPreviewLogic`, а не собирает «слово → замена» сама. Иначе список показывал
    /// бы одно, а конвейер делал другое — расхождение, которое человеку неоткуда заметить.
    ///
    /// Фолбэк на голые поля записи недостижим для валидных записей (невалидные не сохраняются),
    /// но обязан существовать: испорченный вручную файл читается дальше (R29), и такая запись
    /// должна показаться, а не исчезнуть со строки.
    private var preview: VocabularyPreviewLogic.Preview? {
        VocabularyPreviewLogic.preview(word: entry.word, replacement: entry.replacement)
    }

    private var summary: some View {
        HStack(spacing: VocabularyRowLayout.columnSpacing) {
            heardColumn
                .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(KekosoTheme.textTertiary)
                .frame(width: VocabularyRowLayout.arrowWidth)

            Text(preview?.written ?? entry.replacement)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)

            actions
        }
    }

    /// Левая колонка. У термина к слову добавлена пометка «any case»: показанное строчными
    /// «openai» иначе читается как «сработает только на строчном», хотя поиск в словаре
    /// регистронезависим по построению (R2).
    private var heardColumn: some View {
        HStack(spacing: 6) {
            Text(preview?.heard ?? entry.word)
                .font(.system(size: 13))
                .foregroundStyle(KekosoTheme.textSecondary)

            if entry.isTerm {
                Text("any case")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textTertiary)
            }
        }
    }

    /// Действия строки — те же стеклянные кружки, что у строки очереди в Transcribe
    /// (`GlassIconActionButton`). Подписи «Edit» и «Delete» ушли: два слова в каждой строке
    /// длинного списка перетягивали на себя внимание с самих слов, ради которых список и
    /// открыт. Значок без подписи обязан объясняться тултипом — он ниже, вместе с
    /// accessibility-подписью.
    private var actions: some View {
        HStack(spacing: 4) {
            GlassIconActionButton(systemImage: "pencil") { onEdit() }
                .accessibilityLabel("Edit “\(entry.word)”")
                .help("Edit this word")

            // Под курсором значок краснеет — предупреждение до нажатия, а не после. Цвет не
            // единственный признак: символ `trash` говорит о действии сам, и удаление всё
            // равно подтверждается алертом.
            GlassIconActionButton(systemImage: "trash", hoverTint: KekosoTheme.danger) { onDelete() }
                .accessibilityLabel("Delete “\(entry.word)”")
                .help("Delete this word from your vocabulary")
        }
        .frame(width: VocabularyRowLayout.actionsWidth, alignment: .trailing)
    }

    /// Правка на месте: та же строка списка, только с полями. Отдельного окна нет намеренно —
    /// поправить регистр одного слова не то действие, ради которого стоит открывать диалог.
    ///
    /// Плейсхолдеры повторяют заголовки колонок дословно. Человек, открывший правку, видит
    /// поля ровно там, где секунду назад читал «Kekoso hears» и «You get», и не гадает, какое
    /// из них какое.
    private var editorFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: VocabularyRowLayout.columnSpacing) {
                TextField("Kekoso hears", text: $draftWord)
                    .textFieldStyle(.roundedBorder)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textTertiary)
                    .frame(width: VocabularyRowLayout.arrowWidth)
                TextField("You get — leave empty to just fix the spelling", text: $draftReplacement)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { onSave() }
            }

            HStack(spacing: 8) {
                Button("Save") { onSave() }
                    .glassButton(emphasis: .prominent)
                Button("Cancel") { onCancel() }
                    .glassButton()
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}

#Preview("Строка словаря — правописание, замена и правка") {
    VStack(alignment: .leading, spacing: 12) {
        VocabularyColumnHeader()

        VocabularyEntryRow(
            entry: VocabularyEntry(word: "OpenAI"),
            isEditing: false,
            draftWord: .constant(""),
            draftReplacement: .constant(""),
            onEdit: {}, onDelete: {}, onSave: {}, onCancel: {}
        )
        VocabularyEntryRow(
            entry: VocabularyEntry(word: "git hub", replacement: "GitHub"),
            isEditing: false,
            draftWord: .constant(""),
            draftReplacement: .constant(""),
            onEdit: {}, onDelete: {}, onSave: {}, onCancel: {}
        )
        VocabularyEntryRow(
            entry: VocabularyEntry(word: "kekoso", replacement: "Kekoso"),
            isEditing: true,
            draftWord: .constant("kekoso"),
            draftReplacement: .constant("Kekoso"),
            onEdit: {}, onDelete: {}, onSave: {}, onCancel: {}
        )
    }
    .padding(20)
    .frame(width: 620)
    .background(KekosoTheme.windowBackground)
}
