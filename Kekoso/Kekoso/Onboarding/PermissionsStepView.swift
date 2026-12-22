//
//  PermissionsStepView.swift
//  Kekoso
//

import Combine
import SwiftUI

/// Состояние одной строки разрешений на экране онбординга.
enum PermissionRowState: Equatable {
    /// Строка заблокирована предыдущим шагом.
    case locked

    /// Разрешение ещё не запрашивалось.
    case notRequested

    /// В разрешении отказано — нужна кнопка в System Settings, а не повторный промпт:
    /// система показывает промпт только один раз, дальше он молча не появляется.
    case denied

    /// Разрешение выдано.
    case allowed
}

/// Чего именно не хватает строке доступа к клавиатуре.
///
/// Различие существует, потому что за одной строкой стоят **две разные записи TCC**, и
/// закрываются они разными действиями. Пока экран этого не различал, он показывал «Open
/// Settings» в обоих случаях, и человек, честно включивший тумблер Универсального доступа,
/// упирался в неизменившийся статус без единой подсказки, что делать дальше.
nonisolated enum KeyboardPermissionGap: Equatable {
    /// Нет доверия Accessibility. Закрывается тумблером в System Settings.
    case accessibility

    /// Доверие есть, а права отправлять события нет. Тумблером **не** закрывается —
    /// нужен отдельный системный запрос `CGRequestPostEventAccess()`.
    case postEvent
}

/// Правила экрана разрешений.
///
/// Строк на экране две, а разрешений система различает три. Accessibility и право отправлять
/// события — разные записи TCC, но живут в одной панели System Settings, поэтому показывать
/// их двумя строками значило бы пугать пользователя различием, которого он в настройках не
/// увидит. Строка требует обоих: иначе диктовка запишет звук, распознает его и молча не
/// вставит — тот самый тихий отказ, который встречается у конкурентов.
///
/// Но раз строка требует обоих, она обязана и **называть**, чего именно не хватает, и давать
/// работающее действие для каждого случая. Иначе получается ровно тот же тихий отказ, только
/// перенесённый в онбординг.
nonisolated enum PermissionsStepLogic {
    /// Состояние строки микрофона.
    static func microphoneRow(_ snapshot: PermissionsSnapshot) -> PermissionRowState {
        switch snapshot.microphone {
        case .authorized:
            return .allowed
        case .notDetermined:
            return .notRequested
        case .denied:
            return .denied
        }
    }

    /// Состояние строки доступа к клавиатуре. Заблокирована, пока не выдан микрофон —
    /// такой порядок шагов задан референсом продукта.
    static func keyboardRow(_ snapshot: PermissionsSnapshot) -> PermissionRowState {
        guard PermissionsUnlockLogic.isAccessibilityStepUnlocked(snapshot) else { return .locked }
        return keyboardGap(snapshot) == nil ? .allowed : .denied
    }

    /// Какое из двух прав отсутствует. `nil` — оба на месте.
    ///
    /// Порядок проверки не случаен: пока нет доверия Accessibility, системный запрос права
    /// отправлять события показывать бессмысленно — сначала доверие, потом запрос.
    static func keyboardGap(_ snapshot: PermissionsSnapshot) -> KeyboardPermissionGap? {
        if snapshot.accessibility != .authorized { return .accessibility }
        if snapshot.postEvent != .authorized { return .postEvent }
        return nil
    }

    /// Можно ли идти дальше. Требуются все три разрешения, а не две видимые строки: без
    /// права отправлять события вставка не сработает, и узнать об этом пользователь должен
    /// здесь, а не после первой диктовки.
    static func canContinue(_ snapshot: PermissionsSnapshot) -> Bool {
        PermissionsUnlockLogic.isDictationReady(snapshot)
    }

    /// Стоит ли переспрашивать систему, пока экран открыт.
    ///
    /// Разрешения выдаются **не здесь**, а в System Settings, и колбэка о том, что тумблер
    /// щёлкнули, система не даёт (см. `PermissionsService`). Возврата фокуса в приложение
    /// недостаточно: человек мог оставить обе программы на разных мониторах или в Split View и
    /// вовсе не переключаться — тогда единственный сигнал так и не придёт. Пока не выдано всё,
    /// экран обязан спрашивать сам.
    ///
    /// Как только выдано — опрос прекращается: держать таймер на готовом экране значит жечь
    /// батарею ради ответа, который больше не изменится.
    static func shouldKeepPolling(_ snapshot: PermissionsSnapshot) -> Bool {
        !canContinue(snapshot)
    }

    /// Пора ли самим запросить право отправлять события.
    ///
    /// Это единственное из трёх прав, которое **нельзя** выдать тумблером: `kTCCServicePostEvent`
    /// выдаётся только системным запросом `CGRequestPostEventAccess()`. Человек, включивший
    /// Универсальный доступ, разумно считает, что сделал всё, — и упирается в оранжевый текст,
    /// объясняющий, что есть ещё одно право и его надо просить отдельно. Прочитать инструкцию
    /// он должен не вместо действия, а вместо ничего: экран запрашивает право сам, и человек
    /// видит системный промпт с кнопкой «Разрешить».
    ///
    /// Ровно один раз за сессию (`alreadyRequested`): промпт, всплывающий на каждом тике
    /// опроса, — это не помощь, а осада.
    ///
    /// И только когда доверие Accessibility уже есть: до него запрос бессмысленен (см.
    /// `keyboardGap`), и промпт выскочил бы раньше, чем человек сделал первый шаг.
    static func shouldAutoRequestPostEvent(_ snapshot: PermissionsSnapshot, alreadyRequested: Bool) -> Bool {
        guard !alreadyRequested else { return false }
        return keyboardGap(snapshot) == .postEvent
    }

    /// Показывать ли кнопку «я выдал доступ, проверь заново».
    ///
    /// Везде, кроме одного случая: когда не хватает **только** права отправлять события.
    /// Перепроверка спрашивает систему заново (`PermissionsService.recheck`), и для доверия
    /// Accessibility это работает — поле 2026-09-02 подтвердило, что включённый тумблер
    /// подхватывается за секунду. Но `CGRequestPostEventAccess()` до `tccd` не доходит вовсе,
    /// и кнопка, которая заведомо ничего не изменит, — обещание, которого экран не выполнит.
    static func shouldOfferRecheck(_ snapshot: PermissionsSnapshot) -> Bool {
        guard !canContinue(snapshot) else { return false }
        return keyboardGap(snapshot) != .postEvent
    }

    /// Предлагать ли перезапуск.
    ///
    /// Немедленно, если не хватает права отправлять события: другого способа его получить у
    /// процесса нет, и заставлять человека сначала потыкать бесполезные кнопки — это его время.
    ///
    /// В остальных случаях — после того, как он уже нажал «Allow» или сходил в System Settings:
    /// до первой попытки кнопка «перезапустить» читается как «приложение сломано», хотя
    /// разрешение просто ещё не выдавали.
    static func shouldOfferRestart(_ snapshot: PermissionsSnapshot, hasAttempted: Bool) -> Bool {
        guard !canContinue(snapshot) else { return false }
        if keyboardGap(snapshot) == .postEvent { return true }
        return hasAttempted
    }

    /// Главное ли это действие на экране. Там, где перезапуск — единственное, что работает,
    /// он и должен выглядеть как то, что нужно нажать.
    static func isRestartPrimary(_ snapshot: PermissionsSnapshot) -> Bool {
        keyboardGap(snapshot) == .postEvent
    }

    /// Пояснение к перезапуску — почему выданное разрешение может быть не видно.
    static func restartExplanation(_ snapshot: PermissionsSnapshot) -> String {
        if keyboardGap(snapshot) == .postEvent {
            return Localized.text("""
                This one macOS hands out only to a freshly started app. The restart takes a \
                second and loses nothing.
                """)
        }
        return Localized.text("""
            Already allowed it in System Settings? macOS sometimes keeps its old answer until \
            the app starts again.
            """)
    }

    /// Объяснение под строкой микрофона. `nil` — объяснять нечего.
    static func microphoneExplanation(for state: PermissionRowState) -> String? {
        switch state {
        case .allowed, .notRequested:
            return nil
        case .locked:
            return nil
        case .denied:
            return Localized.text("""
                macOS only asks once. Turn Kekoso on under Privacy & Security → Microphone.
                """)
        }
    }

    /// Объяснение под строкой клавиатуры — называет **конкретное** недостающее право.
    static func keyboardExplanation(for state: PermissionRowState, gap: KeyboardPermissionGap?) -> String? {
        switch state {
        case .allowed, .notRequested:
            return nil
        case .locked:
            return Localized.text("Allow the microphone first.")
        case .denied:
            switch gap {
            case .accessibility, .none:
                return Localized.text("""
                    Click Allow and approve the prompt, or turn Kekoso on under \
                    Privacy & Security → Accessibility. Without it Kekoso can hear you \
                    but cannot type for you.
                    """)
            case .postEvent:
                // Не «нажмите Разрешить»: поле 2026-09-02 показало, что в этом состоянии
                // нажимать бесполезно. `CGRequestPostEventAccess()` не доходит до `tccd`
                // вовсе — в системном логе нет ни одного обращения к `kTCCServicePostEvent`,
                // только к `kTCCServiceAccessibility`, — то есть ответ приходит из кеша,
                // снятого процессом при старте. Единственное, что его меняет, — новый процесс.
                return Localized.text("""
                    Accessibility is on. macOS keeps a second, separate permission for sending \
                    keystrokes, and hands it out only to a freshly started app — so Kekoso has \
                    to restart to pick it up.
                    """)
            }
        }
    }
}

/// Шаг онбординга «разрешения»: микрофон и доступ к клавиатуре.
struct PermissionsStepView: View {
    @StateObject private var permissions: PermissionsService

    /// Готов ли шаг. Контейнер онбординга читает это, чтобы включить «Continue».
    @Binding var isReady: Bool

    /// Запрашивали ли уже право отправлять события сами (см. `shouldAutoRequestPostEvent`).
    @State private var hasAutoRequestedPostEvent = false

    /// Пробовал ли человек уже выдать разрешение — нажимал «Allow» или уходил в System
    /// Settings. От этого зависит, предлагать ли перезапуск (см. `shouldOfferRestart`).
    @State private var hasAttempted = false

    /// Часы опроса статусов, пока разрешения не выданы. Секунда — не «почти realtime», а
    /// граница заметности: человек успевает вернуться из System Settings и увидеть зелёную
    /// галочку раньше, чем решит, что ничего не произошло. Три системных вызова раз в секунду
    /// на открытом экране онбординга не стоят ничего.
    private let pollingClock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(isReady: Binding<Bool>, permissions: PermissionsService? = nil) {
        _isReady = isReady
        _permissions = StateObject(wrappedValue: permissions ?? PermissionsService())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            OnboardingStepHeader(
                title: "Two permissions",
                subtitle: "Kekoso needs to hear you and to type for you. Nothing leaves this Mac."
            )

            permissionRow(
                .init(
                    title: "Microphone",
                    subtitle: "So Kekoso can hear what you dictate.",
                    symbol: "mic",
                    panel: .microphone
                ),
                state: PermissionsStepLogic.microphoneRow(permissions.snapshot),
                explanation: PermissionsStepLogic.microphoneExplanation(
                    for: PermissionsStepLogic.microphoneRow(permissions.snapshot)
                ),
                allow: { Task { await permissions.requestMicrophone() } }
            )

            permissionRow(
                .init(
                    title: "Keyboard access",
                    subtitle: "So Kekoso can paste your words where the cursor is.",
                    symbol: "keyboard",
                    panel: .accessibility
                ),
                state: PermissionsStepLogic.keyboardRow(permissions.snapshot),
                explanation: PermissionsStepLogic.keyboardExplanation(
                    for: PermissionsStepLogic.keyboardRow(permissions.snapshot),
                    gap: PermissionsStepLogic.keyboardGap(permissions.snapshot)
                ),
                allow: {
                    hasAttempted = true
                    // Оба запроса подряд: если доверие уже есть, первый ничего не покажет,
                    // а второй выдаст свой собственный системный запрос — именно им и
                    // выдаётся право отправлять события.
                    permissions.promptAccessibilityTrust()
                    permissions.requestPostEventAccess()
                }
            )

            recheckRow

            Spacer()
        }
        .onboardingStepPadding()
        // Статусы TCC система колбэком не отдаёт. Пользователь уходит в System Settings,
        // щёлкает тумблер и возвращается — единственный надёжный момент переспросить.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
            syncReadiness()
        }
        // Возврата фокуса мало: человек может вовсе не переключаться между окнами, а тумблер
        // уже щёлкнуть (см. `shouldKeepPolling`).
        .onReceive(pollingClock) { _ in
            guard PermissionsStepLogic.shouldKeepPolling(permissions.snapshot) else { return }
            permissions.refresh()
            requestPostEventIfItIsTheOnlyThingLeft()
            syncReadiness()
        }
        .onChange(of: permissions.snapshot) { _, _ in syncReadiness() }
        .task { syncReadiness() }
    }

    /// Ручная перепроверка и перезапуск — для случая, когда разрешение выдано, а процесс всё
    /// ещё отвечает старым «нет» (см. `PermissionsService.recheck` и `shouldOfferRestart`).
    ///
    /// Показывается, только пока чего-то не хватает: на готовом экране две лишние кнопки
    /// заставляли бы сомневаться, всё ли в порядке, там, где всё уже в порядке.
    @ViewBuilder
    private var recheckRow: some View {
        if PermissionsStepLogic.shouldKeepPolling(permissions.snapshot) {
            // По центру, а не по левому краю карточек: это не третья строка списка
            // разрешений, а вспомогательное действие под ним. Прижатая влево кнопка читалась
            // бы как продолжение перечня и спорила бы с ним за начало строки.
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    if PermissionsStepLogic.shouldOfferRecheck(permissions.snapshot) {
                        // Не «Check again», а прямая реплика человека: он приходит к этой
                        // кнопке ровно в тот момент, когда уже щёлкнул тумблер и хочет сказать
                        // об этом приложению. Формулировка от первого лица снимает вопрос «что
                        // именно проверить» — проверяются его собственные доступы.
                        Button("I allowed it — check again") {
                            hasAttempted = true
                            permissions.recheck()
                            syncReadiness()
                        }
                        .buttonStyle(GhostButtonStyle())
                    }

                    if PermissionsStepLogic.shouldOfferRestart(permissions.snapshot, hasAttempted: hasAttempted) {
                        Button("Restart Kekoso") { AppRelaunch.relaunch() }
                            .buttonStyle(GhostButtonStyle(
                                emphasis: PermissionsStepLogic.isRestartPrimary(permissions.snapshot)
                                    ? .prominent
                                    : .quiet
                            ))
                    }
                }

                if PermissionsStepLogic.shouldOfferRestart(permissions.snapshot, hasAttempted: hasAttempted) {
                    Text(PermissionsStepLogic.restartExplanation(permissions.snapshot))
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 15)
        }
    }

    /// Просит право отправлять события, когда осталось только оно. Тумблером его не выдать,
    /// а системный запрос покажет промпт — или молча вернёт уже выданное право, обойдя кеш,
    /// из-за которого процесс его не видел (см. `PermissionsService.recheck`).
    private func requestPostEventIfItIsTheOnlyThingLeft() {
        guard PermissionsStepLogic.shouldAutoRequestPostEvent(
            permissions.snapshot,
            alreadyRequested: hasAutoRequestedPostEvent
        ) else { return }

        hasAutoRequestedPostEvent = true
        permissions.requestPostEventAccess()
    }

    private func syncReadiness() {
        isReady = PermissionsStepLogic.canContinue(permissions.snapshot)
    }

    /// Неизменная часть строки разрешения — то, что не зависит от текущего статуса.
    fileprivate struct RowDescription {
        /// `LocalizedStringKey`, а не `String`: обе подписи приходят литералами из `body` и
        /// уезжают прямо в `Text`, где ключ переводится сам — `Text(String)` показал бы их
        /// по-английски на любом языке интерфейса.
        let title: LocalizedStringKey
        let subtitle: LocalizedStringKey
        let symbol: String
        let panel: SettingsPanel
    }

    @ViewBuilder
    private func permissionRow(
        _ description: RowDescription,
        state: PermissionRowState,
        explanation: String?,
        allow: @escaping () -> Void
    ) -> some View {
        let panel = description.panel

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Image(systemName: description.symbol)
                    .font(.system(size: 17))
                    .frame(width: 26)
                    .foregroundStyle(
                        state == .allowed
                            ? AnyShapeStyle(KekosoTheme.accentVertical)
                            : AnyShapeStyle(state == .locked ? KekosoTheme.textTertiary : KekosoTheme.textSecondary)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(description.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KekosoTheme.textPrimary)
                    Text(description.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.textSecondary)
                }

                Spacer()

                switch state {
                case .allowed:
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(KekosoTheme.success)
                        .font(.system(size: 12, weight: .medium))
                case .locked:
                    Button("Allow", action: allow)
                        .buttonStyle(GhostButtonStyle())
                        .disabled(true)
                case .notRequested:
                    Button("Allow", action: allow)
                        .buttonStyle(GhostButtonStyle(emphasis: .prominent))
                case .denied:
                    // «Allow» остаётся доступной и здесь. Раньше в этом состоянии была
                    // только кнопка в System Settings, и системные запросы не вызывались
                    // уже никогда — а право отправлять события выдаётся только запросом,
                    // тумблером его не включить. Экран становился тупиком.
                    HStack(spacing: 6) {
                        Button("Allow", action: allow)
                            .buttonStyle(GhostButtonStyle(emphasis: .prominent))
                        Button("Settings") {
                            // Уход в System Settings — такая же попытка выдать разрешение, как
                            // и «Allow»: именно после неё чаще всего и случается расхождение
                            // между выданным тумблером и тем, что видит процесс.
                            hasAttempted = true
                            permissions.openSettings(panel)
                        }
                            .buttonStyle(GhostButtonStyle())
                    }
                }
            }

            if let explanation {
                Text(explanation)
                    .font(.system(size: 11))
                    .foregroundStyle(state == .denied ? KekosoTheme.warning : KekosoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 40)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Выданное разрешение не подсвечивается рамкой: о готовности говорит зелёная галочка,
        // а градиентная обводка в этом наборе означает выбор или живое состояние. Подсветить
        // оба ряда сразу — значит закричать там, где всё уже в порядке.
        .kekosoBlock()
        .opacity(state == .locked ? 0.5 : 1)
    }
}

#Preview("Разрешения") {
    PermissionsStepView(isReady: .constant(false))
        .frame(width: KekosoTheme.onboardingWindowWidth, height: 470)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
