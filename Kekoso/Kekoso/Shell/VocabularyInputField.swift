//
//  VocabularyInputField.swift
//  Kekoso
//

import SwiftUI

/// Единое поле добавления слова со всей его обвязкой: подсказкой про сочетания клавиш,
/// живым предпросмотром результата, честной фразой про термин и сообщениями об исходе.
///
/// Отдельным типом, чтобы экран словаря остался в принятых в проекте 500 строках на файл —
/// у него хватает и других забот: список, правка, импорт, три состояния диска. Решение о
/// том, что делает ⏎ и ⌘⏎, тут по-прежнему не принимается: поле только различает нажатие
/// и отдаёт его наружу, а отвечает `VocabularyViewLogic.submitIntent`.
struct VocabularyInputField: View {
    @Binding var input: String

    /// Слово, для которого сейчас вводится замена (⌘⏎ уже нажато). `nil` — обычный режим.
    let pendingWord: String?

    let message: String?
    let writeFailure: String?
    var isInputFocused: FocusState<Bool>.Binding

    /// Отправка поля. Параметр — нажато ли с ⌘.
    let onSubmit: (Bool) -> Void
    let onCancelReplacement: () -> Void

    /// Единое поле сверху: ⏎ сохраняет термин, ⌘⏎ переводит **то же** поле ко вводу замены.
    /// Второго пустого поля рядом нет намеренно — человек, пришедший закрепить написание
    /// одного слова, не должен выбирать между двумя пустыми полями, чтобы начать.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pendingWord {
                Text("Replacement for “\(pendingWord)”")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textPrimary)
            }

            inputRow

            Text(keyboardHint)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textTertiary)

            previewSection

            // Честная фраза про термин (R9a, R15) стоит именно здесь, а не в пустом состоянии:
            // обмануться нечем в момент нажатия ⏎, и на пустом словаре она всё равно видна —
            // поле ввода стоит прямо над объяснением пустого раздела. Второй копией внизу
            // экран сказал бы одно и то же дважды подряд.
            Text(VocabularyViewLogic.termCaption)
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            outcomeMessages
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kekosoBlock()
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField(placeholder, text: $input)
                .textFieldStyle(.roundedBorder)
                .focused(isInputFocused)
                .onSubmit { onSubmit(false) }

            commandReturnCatcher

            if pendingWord != nil {
                Button("Back") { onCancelReplacement() }
                    .glassButton()
                    .keyboardShortcut(.cancelAction)
            }

            Button("Add") { onSubmit(false) }
                .glassButton(emphasis: .prominent)
                .disabled(isSubmitDisabled)
        }
    }

    // MARK: - Предпросмотр

    /// Что получится из набранного прямо сейчас.
    ///
    /// Считается тем же движком замен, что применяет диктовка (`VocabularyPreviewLogic`),
    /// а не подстановкой «вместо слова — замену». Это и есть весь смысл блока: объяснить
    /// разницу между правкой написания и заменой слова показанным результатом, а не абзацем
    /// текста, который в интерфейсе не читают.
    private var preview: VocabularyPreviewLogic.Preview? {
        guard let pendingWord else { return VocabularyPreviewLogic.preview(word: input) }
        return VocabularyPreviewLogic.preview(word: pendingWord, replacement: input)
    }

    /// Блок появляется и исчезает затуханием, без движения. Затухание — единственный переход,
    /// который HIG разрешает оставить при включённом Reduce Motion, поэтому отдельной ветки
    /// на эту настройку здесь не нужно. Само содержимое блока не анимируется вовсе: оно
    /// пересчитывается на каждый набранный символ, и вспышка на каждое нажатие мешала бы
    /// читать то, ради чего блок и появился.
    @ViewBuilder
    private var previewSection: some View {
        if let preview {
            VStack(alignment: .leading, spacing: 6) {
                previewColumns(preview)

                if preview.changesNothing {
                    Text(VocabularyViewLogic.previewChangesNothing)
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .kekosoBlock()
            .transition(.opacity)
        }
    }

    /// Те же две колонки и в том же порядке, что у списка записей: человек читает
    /// предпросмотр и список как одну таблицу, а не как два разных объяснения.
    private func previewColumns(_ preview: VocabularyPreviewLogic.Preview) -> some View {
        HStack(spacing: VocabularyRowLayout.columnSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Kekoso hears")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textTertiary)
                Text(preview.heard)
                    .font(.system(size: 13))
                    .foregroundStyle(KekosoTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(KekosoTheme.textTertiary)
                .frame(width: VocabularyRowLayout.arrowWidth)

            VStack(alignment: .leading, spacing: 2) {
                Text("You get")
                    .font(.system(size: 11))
                    .foregroundStyle(KekosoTheme.textTertiary)
                Text(preview.written)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KekosoTheme.textPrimary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Ловушка ⌘⏎ (R12, AC12). `.onSubmit` про модификаторы ничего не знает, поэтому сочетание
    /// ловит невидимая кнопка. `.hidden()` для неё не годится: скрытая так кнопка выпадает из
    /// иерархии вместе со своим сочетанием — отсюда нулевой размер и нулевая прозрачность
    /// вместо честного «скрыть».
    private var commandReturnCatcher: some View {
        Button("Add with a replacement") { onSubmit(true) }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .frame(width: 0, height: 0)
            .opacity(0)
    }

    @ViewBuilder
    private var outcomeMessages: some View {
        if let message {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let writeFailure {
            Text(writeFailure)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var placeholder: String {
        pendingWord == nil
            ? Localized.text("Add a word — a name, a brand, a term")
            : Localized.text("Write it the way you want to see it")
    }

    /// ⌘⏎ ничем себя не выдаёт, поэтому подсказка обязательна: сочетание, о котором негде
    /// узнать, для человека не существует.
    private var keyboardHint: String {
        pendingWord == nil
            ? Localized.text("⏎ saves it as a term · ⌘⏎ lets you type a replacement instead")
            : Localized.text("⏎ saves the pair · Esc goes back to the word")
    }

    /// «Add» гаснет ровно тогда, когда нажатие ни к чему не привело бы, и решает это та же
    /// `submitIntent`, что и ⏎, — иначе кнопка и клавиша однажды разошлись бы в поведении.
    /// В режиме замены поле пустым быть вправе: пустая замена означает «пусть остаётся термином».
    private var isSubmitDisabled: Bool {
        pendingWord == nil && VocabularyViewLogic.submitIntent(for: input, isCommandPressed: false) == .ignore
    }
}
