//
//  MicrophoneStepView.swift
//  Kekoso
//

import Combine
import SwiftUI

/// Шаг онбординга «микрофон»: живая волна и выбор устройства ввода.
///
/// Захват **инжектируется**, а не создаётся здесь. Раньше он лежал в
/// `@State private var capture = MicrophoneCapture()`, и это давало сразу две поломки:
/// SwiftUI пересоздаёт структуру View на каждый проход отрисовки, выражение по умолчанию
/// вычисляется каждый раз заново, и десятки экземпляров рождались и умирали. Движок,
/// который реально запустился, принадлежал уже выброшенному объекту — вьюха читала уровень
/// и ждала `onMicrophoneLive` у другого экземпляра, поэтому волна стояла, а экран сообщал
/// «сигнала нет». Плюс поток `deinit` на произвольных потоках ронял приложение.
///
/// Второе следствие важнее первого: экран обязан слушать тот же захват, что и конвейер
/// диктовки, — свой отдельный экземпляр здесь означал бы два потребителя одного устройства,
/// дерущихся друг с другом, а не один источник истины об устройстве.
///
/// Список устройств — снимок в `@State`, обновляемый по `capture.deviceListChanges`, а не
/// вызов `capture.availableInputDevices()` прямо из тела `body`. `Picker` дёргает источник
/// данных на каждую перерисовку, а обход HAL — не бесплатная операция; считать его на каждый
/// кадр анимации волны значит тормозить экран ради списка, который меняется редко.
struct MicrophoneStepView: View {
    /// Единственный захват приложения.
    let capture: AudioCapture

    /// Устройство, с которого идёт запись. Обновляется на смену системного входа, а не
    /// показывается один раз: человек, переключивший микрофон в системных настройках, должен
    /// увидеть это здесь, иначе экран будет спорить с реальностью.
    @State private var device: AudioInputDevice?

    /// Снимок списка устройств для `Picker` — живой, но пересчитываемый только по приходу
    /// значений из `capture.deviceListChanges`, а не на каждую перерисовку.
    @State private var availableDevices: [AudioInputDevice] = []

    /// UID выбранного устройства. `nil` — системное умолчание. Источник истины —
    /// `AppPreferences.inputDeviceUID`; это поле — его локальное зеркало для `Picker`.
    @State private var selectedUID: String?

    @State private var preferences = AppPreferences()

    @State private var hasLiveSignal = false

    /// Пришёл ли из тэпа хоть один буфер. Отдельно от `hasLiveSignal`: буферы тишины и
    /// отсутствие буферов вовсе — разные диагнозы с разными действиями.
    @State private var hasAudioFlow = false

    @State private var startupError: String?
    @State private var startedAt = Date()
    @State private var now = Date()

    /// Обмен колбэками захвата на время этого экрана (REV-3) — конвейер диктовки может быть
    /// жив под онбордингом (`Run setup again` открывает его поверх работающего конвейера), и
    /// все четыре обработчика (`onMicrophoneLive`/`onAudioFlowing`/`onDeviceChange`/
    /// `onUnusableInputFormat`) обязаны
    /// вернуться прежним владельцам на выходе, а не обнулиться. См. `CaptureCallbackHandoff`.
    @State private var callbackHandoff = CaptureCallbackHandoff()

    /// Сессия захвата, которую этот экран сам получил из своего `capture.start()` — не какая
    /// угодно активная, а именно своя (REV-3). Захват один на приложение, и `cancel()` без
    /// привязки к сессии мог бы оборвать чужую запись: «Run setup again» из настроек открывает
    /// этот экран поверх уже идущей диктовки, глобальный хоткей при этом жив. `nil`, пока экран
    /// ещё не запускал прослушивание сам (первый показ до завершения `capture.start()`).
    @State private var currentSession: AudioSession?

    /// `true`, пока захват занят чужой сессией (диктовкой под открывшимся онбордингом) и
    /// `startListening()` из-за этого не зовёт `capture.start()` (REV-3, вход). Экран не молчит
    /// об этом плоской волной — показывает `MicrophoneStepLogic.captureBusyText` — и повторяет
    /// попытку на каждом тике `clock`, а не заводит отдельный таймер.
    @State private var isWaitingForCapture = false

    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    /// Активность приложения, в котором живёт этот экран (REV-22). Резерв захвата привязан к
    /// видимости окна, а не к существованию вьюхи: ни сворачивание, ни переключение в другое
    /// приложение `onDisappear` не вызывают, и проба продолжала держать микрофон в фоне, молча
    /// глуша глобальный хоткей.
    @Environment(\.controlActiveState) private var controlActiveState

    /// Свёрнуто ли окно. Отдельный сигнал, потому что `controlActiveState` сворачивание не
    /// выражает: у свёрнутого окна активного приложения оно остаётся `.active`.
    @State private var isWindowMiniaturized = false

    /// Номер текущей попытки прослушивания (REV-41). `capture.start()` асинхронный, и пока он
    /// в полёте, экран могут свернуть или устройство — переключить. Номер, снятый до `await` и
    /// сверенный после, отвечает на единственный важный вопрос: та ли это попытка, результат
    /// которой ещё кому-то нужен. Растёт на каждом `startListening()` и на каждом
    /// `releaseProbe()`.
    @State private var probeGeneration = 0

    /// Слушает ли экран прямо сейчас. `false` — окно не перед человеком, захват отпущен.
    private var isProbeActive: Bool {
        MicrophoneStepLogic.shouldHoldProbe(
            for: controlActiveState,
            isMiniaturized: isWindowMiniaturized
        )
    }

    /// Цвет подписи под волной. Тревожный — только когда есть о чём тревожиться: покрасить
    /// ожидание в оранжевый значит напугать человека тем, что идёт нормально.
    private var statusColor: Color {
        switch probeState {
        case .live:
            return KekosoTheme.success
        case .noSignal, .noAudioFlow:
            return KekosoTheme.warning
        case .listening:
            return KekosoTheme.textSecondary
        }
    }

    private var probeState: MicrophoneProbeState {
        MicrophoneStepLogic.probeState(
            hasLiveSignal: hasLiveSignal,
            hasAudioFlow: hasAudioFlow,
            elapsed: now.timeIntervalSince(startedAt)
        )
    }

    /// Выбор устройства в `Picker`. Побочный эффект (запись выбора, применение к захвату,
    /// перезапуск прослушивания) живёт в сеттере кастомного `Binding`, а не в `onChange`:
    /// присваивание `selectedUID` из `beginProbe()` при входе на экран — это просто установка
    /// `@State`, а не выбор пользователя, и не должно перезапускать захват второй раз.
    private var deviceSelection: Binding<String?> {
        Binding(get: { selectedUID }, set: { selectDevice(uid: $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            OnboardingStepHeader(
                title: "Check your microphone",
                subtitle: "Say a few words and check that Kekoso hears you."
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.periwinkle)
                    Text(MicrophoneStepLogic.displayName(for: device))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(KekosoTheme.textPrimary)
                }

                if availableDevices.isEmpty {
                    // AC11-смежное: пустой список без объяснения читается как поломка
                    // приложения, а не как состояние системы.
                    Text(InputDeviceListLogic.emptyStateText)
                        .font(.system(size: 11))
                        .foregroundStyle(KekosoTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker("Input device", selection: deviceSelection) {
                        Text(InputDeviceListLogic.systemDefaultTitle(resolving: availableDevices))
                            .tag(String?.none)

                        ForEach(InputDeviceListLogic.sections(from: availableDevices), id: \.title) { section in
                            Section(section.title) {
                                ForEach(section.devices) { sectionDevice in
                                    Text(sectionDevice.name).tag(Optional(sectionDevice.uid))
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .kekosoBlock()

            WaveformView(levelProvider: capture.levelProvider)
                .frame(height: 72)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .kekosoBlock()

            statusLine

            Spacer()
        }
        .onboardingStepPadding()
        .onReceive(clock) { date in
            now = date
            // Повторяем попытку тем же тактом, что двигает часы «сигнала не было» — отдельного
            // таймера под ожидание освобождения захвата заводить незачем.
            if MicrophoneStepLogic.shouldRetryStart(
                isWaitingForCapture: isWaitingForCapture,
                isProbeActive: isProbeActive
            ) {
                startListening()
            }
        }
        .background(WindowMiniaturizationReporter { isWindowMiniaturized = $0 })
        .onChange(of: controlActiveState) { _, _ in syncProbeWithWindowVisibility() }
        .onChange(of: isWindowMiniaturized) { _, _ in syncProbeWithWindowVisibility() }
        .task { await beginProbe() }
        .task { await observeDeviceList() }
        .onDisappear { releaseProbe() }
    }

    /// Подпись под волной. Порядок веток — это порядок приоритета диагнозов, и он не
    /// произволен: сначала причины, по которым судить о сигнале нечем вовсе (проба отпущена,
    /// движок не поднялся, захват занят), и только потом вердикт о самом сигнале. Показать
    /// «устройство молчит» в любой из первых трёх ситуаций значило бы поставить ложный диагноз.
    @ViewBuilder
    private var statusLine: some View {
        if !isProbeActive {
            Text(MicrophoneStepLogic.probePausedText)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if let startupError {
            Text(startupError)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        } else if isWaitingForCapture {
            // Не ошибка — обычное ожидание, пока захват не освободится. Причина у ожидания две,
            // и подписи у них разные: чужая диктовка (человеку важно знать, что идёт запись) и
            // ещё не завершившийся собственный запуск (записи нет, говорить о ней нельзя).
            Text(capture.isCapturing ? MicrophoneStepLogic.captureBusyText : MicrophoneStepLogic.startPendingText)
                .font(.system(size: 12))
                .foregroundStyle(KekosoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(MicrophoneStepLogic.statusText(for: probeState, deviceName: device?.name))
                .font(.system(size: 12))
                .foregroundStyle(probeState == .live ? KekosoTheme.success : statusColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func beginProbe() async {
        device = capture.currentInputDevice()
        selectedUID = preferences.inputDeviceUID
        availableDevices = capture.availableInputDevices()

        // Окно, открывшееся в фоне, слушать не начинает: за него это сделает `onChange`, когда
        // человек к нему вернётся.
        guard isProbeActive else { return }
        startListening()
    }

    /// Приводит пробу в соответствие с тем, видит ли человек экран прямо сейчас (REV-22).
    ///
    /// Окно ушло с глаз — отпускаем микрофон, вернулось — поднимаем прослушивание заново
    /// (если захват к тому моменту занят диктовкой, `startListening()` сам уйдёт в ожидание).
    /// Проверка резерва здесь не для красоты: `.active` и `.key` сменяют друг друга при щелчке
    /// по другому окну приложения, и без неё каждый такой щелчок перезапускал бы захват на
    /// экране, с которого человек даже не уходил.
    private func syncProbeWithWindowVisibility() {
        guard isProbeActive else {
            releaseProbe()
            return
        }
        guard !capture.isReservedByProbe else { return }
        startListening()
    }

    /// Отпускает захват: экран перестаёт слушать и снимает резерв, глушивший диктовку.
    ///
    /// Зовётся из двух мест — уход окна в фон (REV-22) и выход с экрана, — и обязан быть
    /// идемпотентным: неактивность с последующим `onDisappear` идут подряд. `cancel(session:)`
    /// и `callbackHandoff.end` это обеспечивают сами: первое отменяет только СВОЮ сессию
    /// (`currentSession`, REV-3), второе ничего не делает без парного `begin`.
    private func releaseProbe() {
        // Обесценивает попытку прослушивания, ещё висящую в `await capture.start()` (REV-41).
        probeGeneration += 1

        if let currentSession {
            capture.cancel(session: currentSession)
        }
        currentSession = nil
        isWaitingForCapture = false
        hasLiveSignal = false
        hasAudioFlow = false
        startupError = nil
        capture.isReservedByProbe = false
        callbackHandoff.end(on: capture)
    }

    /// Держит список устройств для `Picker` в `@State`, а не пересчитывает его в `body` при
    /// каждой перерисовке — HAL-обход небесплатный, а `Picker` читает источник данных постоянно.
    private func observeDeviceList() async {
        for await devices in capture.deviceListChanges {
            availableDevices = devices
        }
    }

    /// Применяет выбор устройства из `Picker`: пишет UID в настройки, применяет к захвату и
    /// перезапускает прослушивание — иначе волна на экране продолжала бы показывать сигнал со
    /// старого устройства, пока `selectInputDevice(uid:)` не применяется во время активной
    /// сессии (AC7) и ждёт следующего запуска.
    private func selectDevice(uid: String?) {
        guard uid != selectedUID else { return }
        selectedUID = uid
        preferences.inputDeviceUID = uid

        do {
            try capture.selectInputDevice(uid: uid)
            startListening()
        } catch {
            let text = MicrophoneStepLogic.startupErrorText(for: error)
            startupError = text.isEmpty ? nil : text
        }
    }

    /// Начинает прослушивание при входе на экран.
    ///
    /// Ошибка запуска показывается, а не глотается. До этого здесь стояли два `try?`, и
    /// движок, не сумевший подняться, давал ровно ту же картинку, что молчащий человек:
    /// плоская волна и никакого объяснения. Это тот самый тихий отказ, против которого
    /// написан весь экран.
    private func startListening() {
        // Прежняя попытка с этого момента никого не интересует — чем бы она ни кончилась.
        probeGeneration += 1
        let generation = probeGeneration

        // REV-3, вход: если захват занят чужой сессией (диктовка под открывшимся онбордингом),
        // `capture.start()` звать нельзя вовсе — он безусловно стирает уже накопленные сэмплы
        // диктовки и переставляет активную сессию на пробу, после чего выход с этого экрана
        // обрывает чужую запись. Ждём и повторяем попытку на тике `clock` (см. `onReceive`).
        guard MicrophoneStepLogic.shouldStartProbe(
            isCapturing: capture.isCapturing,
            ownsCurrentSession: currentSession != nil
        ) else {
            isWaitingForCapture = true
            hasLiveSignal = false
            hasAudioFlow = false
            startupError = nil
            return
        }
        isWaitingForCapture = false

        // С этого момента захват принадлежит пробе, и диктовка по хоткею не начинается, пока
        // экран **перед человеком** (`AudioCapture.isReservedByProbe`; уход окна в фон снимает
        // резерв через `releaseProbe`, REV-22). Резерв ставится ДО `capture.start()`,
        // а не после: `start()` асинхронный, и в промежутке нажатый хоткей получил бы
        // `alreadyStarting` от чужой сессии и объявил бы человеку, что микрофон недоступен.
        capture.isReservedByProbe = true

        // Колбэки экрана ставятся здесь же, а не при появлении экрана: пока захват занят чужой
        // диктовкой, подменять её `onAudioFlowing` нельзя — её панель осталась бы висеть на
        // «подключаюсь…». Смена системного входа на лету — единственный способ поменять
        // устройство, поэтому экран обязан её отражать: и именем устройства, и заново начатым
        // отсчётом «сигнала не было», иначе вердикт про молчащий микрофон унаследуется от
        // предыдущего входа.
        callbackHandoff.begin(
            on: capture,
            onMicrophoneLive: { hasLiveSignal = true },
            onAudioFlowing: { hasAudioFlow = true },
            onDeviceChange: { outcome in
                device = capture.currentInputDevice()
                guard case .resumed = outcome else { return }
                hasLiveSignal = false
                hasAudioFlow = false
                startedAt = Date()
                now = Date()
            },
            // REV-25: негодный формат обнаруживается уже на буферах, внутри делегата захвата, и
            // через `throw` из `start()` не выходит — без этого колбэка такое устройство давало
            // бы на экране ровно ту же плоскую волну, что молчащий человек, а написанный для
            // него текст показать было бы нечем.
            onUnusableInputFormat: { error in
                let text = MicrophoneStepLogic.startupErrorText(for: error)
                startupError = text.isEmpty ? nil : text
            }
        )

        // REV-3: отменяем только СВОЮ предыдущую сессию прослушивания (например, при смене
        // устройства в `Picker`). При первом входе на экран `currentSession` ещё `nil` — экран
        // сам ничего не начинал, и отменять тут нечего: живая диктовка, если она идёт, не
        // должна оборваться только оттого, что открылся этот экран.
        if let currentSession {
            capture.cancel(session: currentSession)
        }
        currentSession = nil
        hasLiveSignal = false
        hasAudioFlow = false
        startupError = nil
        startedAt = Date()
        now = Date()

        Task {
            do {
                let session = try await capture.start()

                // REV-41: пока `start()` был в полёте, окно могло уйти с глаз. `releaseProbe()`
                // в тот момент отменять было нечего — `currentSession` ещё `nil`, — и без этой
                // сверки приехавшая следом сессия осталась бы жить без владельца: микрофон
                // работает при свёрнутом окне, индикатор приватности горит, а на экране никого.
                guard generation == probeGeneration else {
                    capture.cancel(session: session)
                    return
                }
                currentSession = session
            } catch AudioCaptureError.alreadyStarting {
                // Предыдущий запуск ещё в полёте. Раньше это можно было просто проглотить: та,
                // летящая попытка всё равно присвоила бы свою сессию. С появлением поколений
                // (REV-41) она этого не сделает — её результат уже устарел, — и молчание здесь
                // означало бы экран, который не слушает и не говорит об этом ни слова.
                // Поэтому — в обычное ожидание, откуда тик часов повторит попытку.
                guard generation == probeGeneration else { return }
                isWaitingForCapture = true
            } catch {
                // Ошибку устаревшей попытки показывать некому и незачем: человек уже либо ушёл
                // с экрана, либо переключил устройство и ждёт вердикта по новому.
                guard generation == probeGeneration else { return }
                let text = MicrophoneStepLogic.startupErrorText(for: error)
                startupError = text.isEmpty ? nil : text
            }
        }
    }
}

#Preview("Микрофон") {
    MicrophoneStepView(capture: MicrophoneCapture())
        .frame(width: KekosoTheme.onboardingWindowWidth, height: 460)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
