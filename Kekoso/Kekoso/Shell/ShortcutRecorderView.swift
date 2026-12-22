//
//  ShortcutRecorderView.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Одна строка раздела настроек `Keyboard Shortcuts` — название, поясняющая подпись и справа
/// либо значки назначенного сочетания с кнопкой очистки, либо приглушённое `Record shortcut`
/// (а у слота с дефолтом — ещё и кнопка возврата к нему) (R1, R2, AC1).
///
/// Вся логика решений — у `ShortcutRecorderLogic` и `ShortcutRecorderInputLogic`, эта вью только
/// переводит физические события `NSEvent` в `RecorderInput` и показывает `RecorderOutcome`.
/// Монитор — локальный (`NSEvent.addLocalMonitorForEvents`), а не глобальный: окно настроек в
/// момент записи активно, поэтому Accessibility для самой записи не нужен (см. research.md →
/// «Раздел настроек»). Глобальный хоткей на время записи гасится отдельно, через
/// `ConfigurationView.onRecordingShortcutChanged`, — по изменению общего `recordingSlot`, а не
/// вызовом отсюда (см. doc-комментарий этого поля ниже, REV-1).
struct ShortcutRecorderView: View {
    /// Slot, который эта строка записывает.
    let action: ShortcutAction

    /// Заголовок строки — «Toggle Recording» и так далее.
    ///
    /// `LocalizedStringKey`, а не `String`: и заголовок, и подпись приходят литералами из
    /// `ShortcutSectionLogic.rows` и уезжают прямо в `Text`, где ключ переводится сам.
    let title: LocalizedStringKey

    /// Поясняющая подпись под заголовком, пока запись не идёт.
    let caption: LocalizedStringKey

    /// Полный набор назначений. Строка читает и пишет только свой `action` внутри него, но
    /// получает набор целиком — `ShortcutRecorderLogic.conflict(of:with:assigningTo:)` должен
    /// видеть остальные три слота, чтобы поймать конфликт до сохранения (R10).
    @Binding var allBindings: ShortcutBindings

    /// Slot, который сейчас пишет во всей секции `Keyboard Shortcuts` целиком, — общее для всех
    /// четырёх строк состояние, поднятое до `ConfigurationView` (REV-1). До этого у каждой
    /// строки был собственный `@State private var isRecording`, и щелчок по второй строке без
    /// единого нажатия клавиши ставил её монитор поверх монитора первой — `NSEvent`-мониторы
    /// вызываются в порядке установки, и первый безусловно поглощал событие раньше, чем оно
    /// доходило до второго. Один общий `Binding` — это и есть тот факт «кто сейчас пишет»,
    /// без которого гонка неустранима в принципе: строка начинает запись, только если
    /// `recordingSlot` свободен или уже указывает на неё, а щелчок по другой строке переводит
    /// его на новое значение и тем самым сам сигнализирует прежней строке, что её сессию пора
    /// свернуть (см. `releaseIfSlotMovedAway`).
    @Binding var recordingSlot: ShortcutAction?
    /// При неполной настройке профиль всё ещё должен позволять освободить занятое сочетание.
    var canAssign = true

    @State private var recorderState = ShortcutRecorderLogic.RecorderState()
    @State private var rejection: String?
    @State private var monitor: Any?

    private var isRecording: Bool { recordingSlot == action }

    private var trigger: ShortcutTrigger? { allBindings.bindings[action] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row
            if !isRecording, let warning = trigger.flatMap(ShortcutRecorderLogic.warning) {
                hint(warning, systemImage: "info.circle", color: KekosoTheme.textSecondary)
            }
            if let rejection {
                hint(rejection, systemImage: "exclamationmark.circle", color: KekosoTheme.warning)
            }
        }
        // Оставленный висеть монитор ловил бы чужие нажатия всё время жизни приложения — окно
        // настроек закрывается куда чаще, чем открывается заново, поэтому снятие монитора здесь
        // не опция, а обязательная часть жизненного цикла строки.
        .onDisappear(perform: cancelRecordingIfNeeded)
        // Запись могла перейти на другую строку без единого нажатия клавиши (клик по соседней
        // строке) — эта строка узнаёт об этом не из своего монитора (у него нет для такого
        // события), а из смены общего `recordingSlot` (REV-1).
        .onChange(of: recordingSlot) { _, newValue in
            releaseIfSlotMovedAway(newValue)
        }
    }

    private var row: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(KekosoTheme.textPrimary)
                Text(isRecording ? "Press keys…" : caption)
                    .font(.system(size: 11))
                    .foregroundStyle(isRecording ? KekosoTheme.blue : KekosoTheme.textSecondary)
            }

            Spacer()

            trailing
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isRecording ? KekosoTheme.controlFill.opacity(0.5) : Color.clear)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isRecording ? KekosoTheme.blue : Color.clear, lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: startRecording)
        .accessibilityAction(named: Text("Record shortcut"), startRecording)
    }

    @ViewBuilder
    private var trailing: some View {
        if isRecording {
            Text("Recording…")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(KekosoTheme.blue)
        } else if let trigger {
            HStack(spacing: 8) {
                KeycapView(trigger: trigger)
                Button(action: clear) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(GlassIconButtonStyle(diameter: 22))
                .help("Clear shortcut")
            }
        } else {
            HStack(spacing: 8) {
                Text("Record shortcut")
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.textTertiary)
                // Кнопка возврата к дефолту показывается ровно тогда, когда ей есть что
                // вернуть, — то есть у пустого слота, у которого дефолт вообще есть
                // (`toggleRecording` и `cancelRecording`, см. `ShortcutBindings.default`).
                // Без неё Esc, снятый с Cancel Recording, вернуть было бы нечем: рекордер
                // трактует нажатие Esc как отмену записи и назначить его в принципе не может
                // (см. doc-комментарий `RecorderInput.escape`).
                if let fallback = ShortcutBindings.default.bindings[action] {
                    Button { restoreDefault(fallback) } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(GlassIconButtonStyle(diameter: 22))
                    .help("Restore default")
                }
            }
        }
    }

    private func hint(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.system(size: 11))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Запись

    private func startRecording() {
        guard canAssign, recordingSlot != action else { return }
        recordingSlot = action
        rejection = nil
        recorderState = ShortcutRecorderLogic.RecorderState()

        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged, .otherMouseDown]
        ) { event in
            handle(event)
            // `nil` — событие не уходит дальше в интерфейс: иначе, скажем, пробел нажал бы
            // кнопку под курсором раньше, чем рекордер решит, что с ним делать.
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        guard let input = Self.recorderInput(for: event) else { return }
        // Отпускание модификатора после отклонённого аккорда не должно затирать причину отказа.
        if case .profile = action, case .modifierReleased = input, rejection != nil { return }
        let outcome = recorderState.handle(input, slot: action, bindings: allBindings)

        switch outcome {
        case .assign(let newTrigger):
            allBindings.bindings[action] = newTrigger
            stopRecording()
        case .clear:
            allBindings.bindings[action] = nil
            stopRecording()
        case .cancel:
            stopRecording()
        case .reject(let reason):
            // Отказ оставляет слот в режиме записи — человек может тут же нажать другое
            // сочетание, а не упереться в замороженный рекордер.
            rejection = reason
        }
    }

    /// Сессия этой строки завершена её собственным решением (назначение, очистка, отмена) —
    /// освобождает общий `recordingSlot` и снимает монитор. `onChange(of: recordingSlot)`
    /// секции сама заметит переход в `nil` и разбудит глобальный хоткей — вызывать это отсюда
    /// не нужно.
    private func stopRecording() {
        recordingSlot = nil
        rejection = nil
        stopMonitoring()
    }

    /// Строка исчезла с экрана (закрытие окна настроек) посреди собственной записи — снимает
    /// монитор и освобождает `recordingSlot`, чтобы он не остался висеть на действии строки,
    /// которой больше нет.
    private func cancelRecordingIfNeeded() {
        guard isRecording else { return }
        recordingSlot = nil
        rejection = nil
        stopMonitoring()
    }

    /// Запись перешла на другую строку (REV-1): если монитор этой строки ещё жив, а
    /// `recordingSlot` уже указывает не на неё, значит щелчок по другой строке случился раньше,
    /// чем эта строка успела сама себя остановить, — самое время снять с себя монитор и убрать
    /// подсказку отказа. `recordingSlot` трогать не нужно: он уже принадлежит другой строке.
    private func releaseIfSlotMovedAway(_ newValue: ShortcutAction?) {
        guard newValue != action, monitor != nil else { return }
        rejection = nil
        stopMonitoring()
    }

    private func stopMonitoring() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    /// Снимает назначение слота (R2): кнопка ✕ рядом со значком сочетания. Именно снимает,
    /// а не возвращает значение по умолчанию, — «сброс к дефолту» на слоте, который и так
    /// стоит на дефолте (Toggle Recording → правый ⌘ у чистой установки), выглядел как
    /// сломанная кнопка: нажатие честно отрабатывало и ничего не меняло. Назначить сочетание
    /// заново — клик по строке; вернуть дефолт — кнопка ↺, появляющаяся у пустого слота.
    private func clear() {
        allBindings.bindings[action] = nil
    }

    /// Возвращает слоту значение из `ShortcutBindings.default`.
    private func restoreDefault(_ fallback: ShortcutTrigger) {
        allBindings.bindings[action] = fallback
    }

    // MARK: - NSEvent → RecorderInput

    /// Переводит одно физическое событие локального монитора в примитивы и зовёт
    /// `ShortcutRecorderInputLogic` — единственное место, которое решает, что это за вход
    /// рекордера, включая саму диспетчеризацию по типу события (`eventKind(for:)` — раньше жила
    /// прямо здесь, вне тестов, см. WARN из ревью тестов). Вью здесь только достаёт поля из
    /// `NSEvent` (REV-3).
    private static func recorderInput(for event: NSEvent) -> ShortcutRecorderLogic.RecorderInput? {
        guard let kind = ShortcutRecorderInputLogic.eventKind(for: event.type) else { return nil }
        return ShortcutRecorderInputLogic.recorderInput(
            for: kind,
            keyCode: Int(event.keyCode),
            rawFlags: rawFlags(of: event),
            mouseButton: Int(event.buttonNumber)
        )
    }

    /// Сырые биты `CGEventFlags` события. Через `event.cgEvent`, а не `NSEvent.modifierFlags`:
    /// `ShortcutTrigger.combination` и device-dependent биты `HotkeyKeyCode.pressedMask`
    /// определены именно в терминах `CGEventFlags` (см. doc-комментарий `ShortcutTrigger`),
    /// и мост `NSEvent.cgEvent` даёт их без риска, что два похожих, но не тождественных API
    /// разъедутся по битам. `cgEvent` может быть `nil` для синтетических `NSEvent` (например,
    /// созданных тестами) — тогда битовые маски совпадают и с `modifierFlags.rawValue`
    /// напрямую, это тот же набор бит, унаследованный от общего Carbon-происхождения обоих API.
    private static func rawFlags(of event: NSEvent) -> UInt64 {
        event.cgEvent?.flags.rawValue ?? UInt64(event.modifierFlags.rawValue)
    }
}

#Preview("Пустой слот") {
    ShortcutRecorderView(
        action: .pushToTalk,
        title: "Push to Talk",
        caption: "Hold to record, release when done",
        allBindings: .constant(.default),
        recordingSlot: .constant(nil)
    )
    .padding(20)
    .frame(width: 420)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Назначенный слот") {
    ShortcutRecorderView(
        action: .toggleRecording,
        title: "Toggle Recording",
        caption: "Starts and stops recording",
        allBindings: .constant(.default),
        recordingSlot: .constant(nil)
    )
    .padding(20)
    .frame(width: 420)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Комбинация с предупреждением про Secure Input") {
    ShortcutRecorderView(
        action: .cancelRecording,
        title: "Cancel Recording",
        caption: "Discards the active recording",
        allBindings: .constant(
            ShortcutBindings(bindings: [.cancelRecording: .combination(keyCode: 0x31, modifiers: 0x80000)])
        ),
        recordingSlot: .constant(nil)
    )
    .padding(20)
    .frame(width: 420)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}
