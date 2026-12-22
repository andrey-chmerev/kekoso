//
//  ConfigurationView.swift
//  Kekoso
//

import AppKit
import SwiftUI

/// Правила раздела настроек.
nonisolated enum ConfigurationLogic {
    /// Предупреждение про левый ⌘. `nil` для любой другой клавиши — предупреждать не о чем.
    ///
    /// Левый ⌘ допустим, но именно его посылает слой вставки, и тогда структурное разделение
    /// сторон перестаёт работать: от самоперехвата остаётся только метка события. Метка
    /// проверена экспериментально и держит, но сообщить о снижении запаса прочности честнее,
    /// чем промолчать.
    ///
    /// Единственный оставшийся вызывающий — `ShortcutRecorderLogic.warning(for:)`, и только для
    /// левого ⌘: у Fn там своя формулировка (про внешние клавиатуры и «Press 🌐 key to» → «Do
    /// Nothing»), не совпадающая с этой ни по причине, ни по тексту, так что ветка про Fn здесь
    /// была бы мёртвым кодом — не только неверным по факту (текст был бы неточным, если бы кто-то
    /// стал звать её для Fn), но и недостижимым: до неё физически не дотянуться ни одним живым
    /// вызовом (REV-7). Функция при этом не удалена — `ShortcutRecorderLogic.warning(for:)`
    /// переиспользует именно её для левого ⌘, чтобы одна и та же формулировка не разъехалась
    /// в двух местах при правке одной из них.
    static func keyWarning(for keyCode: Int) -> String? {
        switch keyCode {
        case HotkeyKeyCode.leftCommand:
            return Localized.text("""
                Kekoso presses left Command itself when it pastes. \
                This still works, but right Command leaves more margin for error.
                """)
        default:
            return nil
        }
    }

    /// Подпись устройства ввода. `nil` — устройств ввода в системе нет вовсе.
    static func deviceTitle(_ device: AudioInputDevice?) -> String {
        MicrophoneStepLogic.displayName(for: device)
    }

    /// URL панели System Settings → Sound — куда ведёт кнопка, когда устройств ввода в системе
    /// нет вовсе (AC11). Отдельная панель от `PermissionsService.SettingsPanel`: там речь про
    /// разрешения TCC, здесь — про список входов, это разные экраны System Settings.
    static let soundSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")

    /// Пояснение под переключателем автообновлений — адрес и частота названы там же, где
    /// человек принимает решение, а не только в About.
    ///
    /// `LocalizedStringKey`, а не `String`: строка едет прямо в `Text` внутри раздела, и
    /// ключом она переведётся сама, тогда как готовый `String` дошёл бы до экрана английским
    /// на любом языке интерфейса.
    static let automaticUpdatesExplanationKey: LocalizedStringKey =
        "Kekoso checks updates.kekoso.app once a day and always asks before installing anything."

    /// Значение переключателя автопроверки. Читается у апдейтера, а не из `AppPreferences`:
    /// вторая копия этой настройки разъехалась бы с первым же обновлением, поставленным
    /// мимо переключателя (R6). Апдейтера нет — переключатель выключен и это правда:
    /// проверок действительно не будет.
    @MainActor
    static func automaticUpdates(of updates: (any UpdateChecking)?) -> Bool {
        updates?.automaticallyChecksForUpdates ?? false
    }

    /// Применяет новое значение переключателя. Отдельной функцией, а не строкой внутри
    /// `onChange`, чтобы тест мог доказать: значение уходит в апдейтер и больше никуда.
    @MainActor
    static func applyAutomaticUpdates(_ isOn: Bool, to updates: (any UpdateChecking)?) {
        updates?.automaticallyChecksForUpdates = isOn
    }

    /// Доступна ли ручная проверка прямо сейчас (AC7): нет — пока идёт предыдущая проверка
    /// или установка, и когда апдейтера нет вовсе.
    @MainActor
    static func canCheckNow(_ updates: (any UpdateChecking)?) -> Bool {
        updates?.canCheckForUpdates ?? false
    }
}

/// Раздел Configuration: выбор устройства ввода, вид окна записи (`appearanceSection`,
/// вынесен в `ConfigurationView+Appearance.swift`), сочетания клавиш (`shortcutsSection`,
/// вынесен в `ConfigurationView+Shortcuts.swift`) и переоткрытие онбординга.
struct ConfigurationView: View {
    /// Применение изменившегося хоткея к живому монитору. Инжектируется: раздел не должен
    /// знать, как устроен `CGEventTap`.
    let onHotkeyChanged: () -> Void

    /// Пока строка раздела `Keyboard Shortcuts` записывает новое сочетание, глобальный хоткей
    /// обязан молчать — иначе человек начнёт диктовать вместо назначения клавиши. Раздел сам
    /// не умеет ставить монитор на паузу (это забота `AppEnvironment`/`HotkeyMonitor`), поэтому
    /// он только сообщает наверх, что запись началась (`true`) или закончилась (`false`), тем
    /// же приёмом проброса, что и `onHotkeyChanged`. Зовётся из одного места —
    /// `shortcutsSection` в `ConfigurationView+Shortcuts.swift`, по переходу общего
    /// `recordingSlot` между `nil` и не-`nil` (REV-1), а не из самих строк: так факт наверх
    /// уходит ровно один раз на каждый переход, независимо от того, в каком порядке SwiftUI
    /// пересчитает соседние строки.
    let onRecordingShortcutChanged: (Bool) -> Void

    /// Устройства ввода, доступные прямо сейчас, — снимок для первой отрисовки пикера (берётся
    /// в `init`, до первого кадра), пока не пришло первое значение из `deviceListChanges`.
    let availableDevices: () -> [AudioInputDevice]

    /// Устройство, с которого запись идёт фактически, — с учётом деградации выбора (R9): если
    /// выбранное устройство временно отсутствует, здесь окажется системное умолчание, а не то,
    /// что выбрано в пикере.
    let currentDevice: () -> AudioInputDevice?

    /// Применяет выбор из пикера. Раздел сам ничего не сохраняет — сохранение в
    /// `AppPreferences` и передача в захват делает `AppEnvironment.selectInputDevice(uid:)`.
    let selectDevice: (String?) throws -> Void

    /// Живой поток списка устройств. Источник — `AudioDeviceWatcher` внутри захвата: он следит
    /// за HAL весь срок жизни приложения независимо от того, идёт запись или нет, поэтому
    /// подписка отсюда не зажигает индикатор записи в Control Center (Pitfall 16) — раздел
    /// настроек открыт куда дольше и чаще, чем идёт диктовка, и держать микрофон горячим всё
    /// это время значило бы обмануть главное обещание приватности.
    let deviceListChanges: () -> AsyncStream<[AudioInputDevice]>

    /// Апдейтер — за протоколом и опционально, ровно тем же, чем его отдаёт `AppEnvironment`
    /// (R6, R8). Замыкание, а не значение: раздел спрашивает состояние в момент отрисовки,
    /// а не запоминает снимок, сделанный при создании окна.
    let updates: () -> (any UpdateChecking)?

    /// Проигрывание звука границ записи — за протоколом и опционально: превью в разделе
    /// Sound Effects должно звучать тем же плеером, что и сама запись, иначе человек услышит
    /// в настройках не то, что услышит при диктовке.
    let sounds: (any SoundEffectPlaying)?

    /// Автозапуск при входе в систему — за протоколом и опционально, как и апдейтер выше.
    /// `nil` — раздел показывает переключатель выключенным и неактивным: врать про автозапуск,
    /// которым некому управлять, хуже, чем честно показать, что он недоступен.
    let loginItem: (any LoginItemControlling)?

    /// Смена срока хранения истории применяется сразу, а не при следующем запуске: обещание
    /// «старше месяца удаляется» человек проверяет в ту же минуту, в которую его выбрал.
    /// Саму уборку делает `AppEnvironment.pruneHistory` — раздел не знает про хранилища.
    let onHistoryRetentionChanged: () -> Void
    let onPreviewRecordingMascot: () -> Void

    /// Статусы системных разрешений — нужны разделу `Keyboard Shortcuts`, чтобы не показывать
    /// рабочими сочетания, которых приложение физически не услышит (см. `ShortcutAccessLogic`).
    ///
    /// `@StateObject` со своим экземпляром, а не проброс замыканий через `MainWindowView`, —
    /// тем же приёмом, что уже применён в `PermissionsStepView`: сервис читает состояние TCC
    /// тремя системными вызовами и ничем не владеет, так что второй экземпляр не заводит
    /// второго источника правды — правда живёт в TCC, а не в объекте. Инъекция оставлена ради
    /// превью и тестов.
    @StateObject var permissions: PermissionsService

    // Состояния ниже — без `private`: разделы Appearance, Keyboard Shortcuts и Application
    // вынесены в `ConfigurationView+Appearance.swift`, `+Shortcuts.swift` и `+Application.swift`,
    // а Swift не пускает расширение из другого файла к приватным членам (тот же случай, что
    // `AppEnvironment.panel` и `hotkey`). Остальные состояния раздела приватности не теряют.
    @State var preferences = AppPreferences()
    @State var appearance: AppearanceSetting

    /// Выбранный язык интерфейса; `nil` — «как в системе». Живёт рядом с `appearance` по той
    /// же причине: это настройка, применяемая к уже открытым окнам, и пикер обязан показывать
    /// то же значение, что видит остальное приложение.
    @State var interfaceLanguage: AppLanguage?
    @State var recordingWindow: RecordingWindowStyle
    @State var callRecordingMascotEnabled: Bool
    @State var recordingMascotCharacter: RecordingMascotCharacter
    @State var shortcuts: ShortcutBindings

    /// Slot, который сейчас записывает во всей секции `Keyboard Shortcuts` (REV-1) — общий факт
    /// «кто сейчас пишет» на все четыре строки сразу, без которого щелчок по одной строке во
    /// время записи другой отбирал бы у неё сочетание (см. doc-комментарий
    /// `ShortcutRecorderView.recordingSlot`). Живёт на уровне раздела, а не строки: ровно один
    /// слот может писать в любой момент, и решать это обязана общая точка, а не каждая строка
    /// порознь.
    @State var recordingSlot: ShortcutAction?

    @State private var deviceUID: String?
    @State private var devices: [AudioInputDevice] = []
    @State private var resolvedDeviceName: String?
    @State var automaticUpdates: Bool

    /// Отражение состояния системы, а не отдельная настройка (см. `LoginItemControlling`):
    /// значение читается у системы при появлении раздела и после каждой неудачной попытки.
    @State var launchAtLogin = false

    /// Текст отказа системы на попытку включить автозапуск — `nil`, когда отказа не было.
    @State var loginItemFailure: String?

    @State var historyRetention: HistoryRetention
    @State var soundEffects: SoundEffectStyle
    @State var soundEffectVolume: Double

    init(
        onHotkeyChanged: @escaping () -> Void = {},
        onRecordingShortcutChanged: @escaping (Bool) -> Void = { _ in },
        availableDevices: @escaping () -> [AudioInputDevice] = { [] },
        currentDevice: @escaping () -> AudioInputDevice? = { nil },
        selectDevice: @escaping (String?) throws -> Void = { _ in },
        deviceListChanges: @escaping () -> AsyncStream<[AudioInputDevice]> = { AsyncStream { $0.finish() } },
        updates: @escaping () -> (any UpdateChecking)? = { nil },
        sounds: (any SoundEffectPlaying)? = nil,
        loginItem: (any LoginItemControlling)? = nil,
        onHistoryRetentionChanged: @escaping () -> Void = {},
        onPreviewRecordingMascot: @escaping () -> Void = {},
        permissions: PermissionsService? = nil
    ) {
        self.onHotkeyChanged = onHotkeyChanged
        self.onRecordingShortcutChanged = onRecordingShortcutChanged
        self.availableDevices = availableDevices
        self.currentDevice = currentDevice
        self.selectDevice = selectDevice
        self.deviceListChanges = deviceListChanges
        self.updates = updates
        self.sounds = sounds
        self.loginItem = loginItem
        self.onHistoryRetentionChanged = onHistoryRetentionChanged
        self.onPreviewRecordingMascot = onPreviewRecordingMascot

        _permissions = StateObject(wrappedValue: permissions ?? PermissionsService())
        _automaticUpdates = State(initialValue: ConfigurationLogic.automaticUpdates(of: updates()))

        let preferences = AppPreferences()
        _appearance = State(initialValue: preferences.appearance)
        _interfaceLanguage = State(initialValue: preferences.interfaceLanguage)
        _recordingWindow = State(initialValue: preferences.recordingWindow)
        _callRecordingMascotEnabled = State(initialValue: preferences.callRecordingMascotEnabled)
        _recordingMascotCharacter = State(initialValue: preferences.callRecordingMascotCharacter)
        _shortcuts = State(initialValue: preferences.shortcuts)
        _historyRetention = State(initialValue: preferences.historyRetention)
        _soundEffects = State(initialValue: preferences.soundEffects)
        _soundEffectVolume = State(initialValue: preferences.soundEffectVolume)
        _deviceUID = State(initialValue: preferences.inputDeviceUID)
        // Снимок устройств — здесь, а не в `.task`: тот выполняется после первого кадра, и
        // секция микрофона успевала мигнуть объяснением «No microphones found» на машине с
        // подключённым микрофоном. Сообщение о пустой системе, показанное до того, как систему
        // спросили, — прямая неправда; опрос HAL стоит меньше, чем этот кадр.
        _devices = State(initialValue: availableDevices())
        _resolvedDeviceName = State(initialValue: currentDevice()?.name)
    }

    var body: some View {
        // `Form` + `.grouped` вместо самодельных карточек: он выравнивает подписи всех
        // секций в одну колонку — то, чего вручную не добиться, пока каждая секция сама
        // решает, где у неё метка. Ровно так устроены System Settings, и человек читает
        // такой экран не глядя.
        //
        // Системный фон формы скрыт: окно красит фирменный градиент (DEC-007), и второй
        // слой системной подложки поверх него дал бы серую заплату вместо фона.
        // Порядок секций — по частоте обращения: микрофон человек проверяет и меняет чаще
        // всего (сменились наушники — сменился вход), вид окна записи следом, а сочетания
        // клавиш назначаются один раз и потом почти не трогаются.
        Form {
            // Заголовок страницы уезжает вместе с содержимым (как в Transcribe, Vocabulary
            // и Models library) — он вклеен в шапку первой секции, см. `microphoneSection`.
            microphoneSection
            appearanceSection
            shortcutsSection
            soundSection
            applicationSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // Только живой поток: первый снимок списка и фактическое устройство уже прочитаны
        // в `init`, до первой отрисовки.
        .task {
            for await updated in deviceListChanges() {
                devices = updated
                // Список входов мог поменяться в обход пикера (устройство пропало/появилось),
                // а деградация на умолчание (R9) значит, что фактическое устройство записи
                // могло смениться вместе с ним — подпись обязана это отразить.
                resolvedDeviceName = currentDevice()?.name
            }
        }
    }

    /// Раздел микрофона: живой список устройств, сгруппированный `InputDeviceListLogic`, и
    /// применение выбора сразу. Список пуст — вместо пустого пикера явное объяснение и кнопка
    /// в системные настройки звука (AC11): пустой пикер читался бы как поломка, а не как
    /// состояние системы.
    private var microphoneSection: some View {
        Section {
            if devices.isEmpty {
                Text(InputDeviceListLogic.emptyStateText)
                    .font(.system(size: 12))
                    .foregroundStyle(KekosoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Sound Settings", action: openSoundSettings)
                    .buttonStyle(GhostButtonStyle(emphasis: .quiet))
            } else {
                Picker("Input", selection: $deviceUID) {
                    Text(InputDeviceListLogic.systemDefaultTitle(resolving: devices)).tag(String?.none)
                    ForEach(InputDeviceListLogic.sections(from: devices), id: \.title) { deviceSection in
                        Section(deviceSection.title) {
                            ForEach(deviceSection.devices) { device in
                                Text(ConfigurationLogic.deviceTitle(device)).tag(Optional(device.uid))
                            }
                        }
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 360)
                .onChange(of: deviceUID) { _, newUID in
                    try? selectDevice(newUID)
                    // Пересчёт строго после попытки применения: если выбор не удался или
                    // произошла деградация на умолчание (R9), подпись должна показать то
                    // устройство, с которого запись пойдёт фактически, а не то, что выбрано
                    // в пикере.
                    resolvedDeviceName = currentDevice()?.name
                }

                if let resolvedDeviceName {
                    Text("Recording from \(resolvedDeviceName).")
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.textSecondary)
                }
            }
        } header: {
            pageHeader(Localized.text("Microphone"))
        }
    }

    /// Шапка первой секции формы: заголовок страницы и подпись самой секции одной колонкой.
    ///
    /// Заголовок живёт именно здесь, а не отдельной строкой формы и не прибитой над ней
    /// шапкой, по двум причинам сразу. Снаружи формы он оставался неподвижным, а содержимое
    /// уезжало под него, обрезаясь ровно по его нижней кромке, — обрез читался как дефект
    /// отрисовки, а не как край списка; в остальных разделах (Transcribe, Vocabulary, Models
    /// library) заголовок прокручивается вместе с содержимым. Строкой формы он тоже быть не
    /// может: `.formStyle(.grouped)` рисует фон карточки под каждой строкой (и
    /// `.listRowBackground(.clear)` его не снимает — фон рисует контейнер группы, а не
    /// строка), так что заголовок ехал бы по экрану на прямоугольной подложке. Шапки секций
    /// контейнер не красит — это единственное место формы, куда крупный текст встаёт без неё.
    ///
    /// Отсюда следствие: заголовок страницы принадлежит той секции, которая идёт в форме
    /// первой. Меняется порядок секций — шапку нужно перенести вместе с ним.
    private func pageHeader(_ sectionTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Configuration")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(KekosoTheme.textPrimary)
                .textCase(nil)
            Text(sectionTitle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private func openSoundSettings() {
        guard let url = ConfigurationLogic.soundSettingsURL else { return }
        NSWorkspace.shared.open(url)
    }

}

#Preview("Configuration") {
    ConfigurationView(
        availableDevices: {
            [
                AudioInputDevice(id: 51, uid: "BuiltInMic", name: "MacBook Pro Microphone", isDefault: true),
                AudioInputDevice(id: 74, uid: "AirPods-Pro-1A2B", name: "AirPods Pro", isDefault: false)
            ]
        },
        currentDevice: {
            AudioInputDevice(id: 51, uid: "BuiltInMic", name: "MacBook Pro Microphone", isDefault: true)
        }
    )
    .frame(width: 640, height: 560)
    .background(KekosoTheme.windowBackground)
    .preferredColorScheme(.dark)
}

#Preview("Configuration — no microphones") {
    ConfigurationView(availableDevices: { [] })
        .frame(width: 640, height: 560)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
