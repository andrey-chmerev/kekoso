//
//  VocabularyImportPanel.swift
//  Kekoso
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Панель импорта словаря: зона приёма файла, выбор файла вручную, файл-пример и отчёт
/// о разборе (R16, R17, R22, R25).
///
/// Отдельная `View`, а не кусок раздела внутри списка записей, по двум причинам сразу.
/// Техническая: `.dropDestination` внутри `List` не срабатывает — приём файла обязан жить
/// вне списка (research.md Pitfall 10). Смысловая: панель ничем не владеет — ни словарём,
/// ни диском. Она читает байты, зовёт готовый разбор и отдаёт **разобранные строки** наружу
/// (`onParsed`), а сливает их со словарём и пишет на диск раздел. Иначе импорт научился бы
/// писать на диск в обход единственного хранилища, и «отменить импорт» стало бы нечем.
///
/// Слияние здесь не делается ещё и потому, что делать его тут физически небезопасно. Разбор
/// файла у предела в 4 МБ идёт секунды и живёт в фоновой задаче; словарь, переданный панели
/// параметром, был бы снимком на момент **старта** задачи, а лёг бы на диск в момент её
/// **конца**. Всё, что человек успел сделать в промежутке — добавить слово, удалить другое,
/// импортировать второй файл, — устаревший снимок затёр бы молча. Сливает тот, у кого список
/// в руках в момент записи, и устаревшему снимку тогда неоткуда взяться по построению.
///
/// Ни одного собственного решения здесь тоже нет: какой файл из перетащенной пачки годится
/// и какими словами отказать — `VocabularyViewLogic`, как читать файл и что сказать про
/// строки — `VocabularyLogic`. Дубль любого из этих правил во вьюхе однажды разошёлся бы
/// с оригиналом, и человек получил бы разные ответы на перетаскивание и на выбор файла
/// кнопкой — тем более что оба пути здесь ведут в одну и ту же `handleIncoming`.
struct VocabularyImportPanel: View {
    /// Разобранный файл — наружу, владельцу словаря. Замыкание, а не хранилище в параметрах,
    /// тем же приёмом, что `TranscribeView.onWatchedFolderChanged`: панель остаётся собираемой
    /// и превьюшимой без живого хранилища.
    ///
    /// Возвращает готовый отчёт об импорте (R25) или `nil`, если показывать нечего. Печатает
    /// отчёт панель, но знает его только владелец: одна и та же горстка строк — это «3 записи
    /// добавлены», если словарь лёг на диск, и совсем другая новость, если не лёг.
    private let onParsed: (ParsedFile) -> String?

    @State private var isTargeted = false

    /// Всё, о чём пришлось сказать «не импортировалось», — списком, а не одной строкой:
    /// одно перетаскивание порождает сразу две новости («этот файл не того формата»
    /// и «за раз импортируется один»), и вторая не должна затирать первую.
    @State private var problems: [String] = []

    /// Отчёт об импорте целиком из `VocabularyLogic.report(for:)` (R25) — панель его не
    /// сочиняет и не дополняет.
    @State private var report: String?

    /// Файл, ждущий подтверждения из-за неопределимой кодировки (R22, AC18).
    @State private var pendingImport: PendingImport?

    /// Файл, отданный в фон, и поколение, которым он себя опознаёт. `nil` — панель ничего
    /// не ждёт (см. `apply(_:fileName:)`).
    @State private var request: ImportRequest?

    init(onParsed: @escaping (ParsedFile) -> String?) {
        self.onParsed = onParsed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)

            dropZone

            if !problems.isEmpty {
                problemsText
            }

            if let report {
                reportText(report)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // `.task(id:)`, а не свободный `Task {}`: SwiftUI сам снимает задачу, когда меняется
        // идентификатор (человек бросил второй файл) и когда панель уходит с экрана (человек
        // ушёл в другой раздел). Свободная задача не отменяется ни там, ни там — она доживает
        // до конца и дописывает словарь за уже несуществующую вьюху. Отмена при этом не
        // мгновенная: `Task.detached` внутри её не наследует, поэтому разбор честно
        // досчитывается, а вот применять результат ему уже не дают — два раза.
        .task(id: request) {
            guard let pending = request else { return }
            let outcome = await Self.perform(pending.work)
            guard !Task.isCancelled,
                  VocabularyImportLogic.acceptsResult(
                      generation: pending.generation,
                      current: request?.generation
                  )
            else { return }
            apply(outcome, fileName: pending.name)
        }
        .alert(
            Self.encodingWarningTitle,
            isPresented: encodingWarningPresented,
            presenting: pendingImport
        ) { pending in
            Button("Import Anyway") { importAnyway(pending) }
            Button("Cancel", role: .cancel) { cancelPendingImport(pending) }
        } message: { pending in
            // Причина уже сформулирована детектором для человека и заканчивается действием
            // («пересохраните файл в UTF-8») — своего текста здесь быть не должно.
            Text(pending.reason)
        }
    }

    // MARK: - Зона приёма (R16, AC14, AC19)

    /// `.dropDestination(for: URL.self)`, а не `.onDrop` с `NSItemProvider`: на macOS 15+
    /// `loadObject` отдаёт файл только после `dropExited`, и импорт начинался бы с задержкой
    /// в неопределённый момент (research.md Pitfall 11). Подсветка при наведении — через
    /// `kekosoBlock(highlighted:)`, тем же языком, что и зона приёма раздела Transcribe:
    /// вторая собственная обводка рядом с первой означала бы «активно» двумя способами.
    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 30))
                .foregroundStyle(KekosoTheme.textTertiary)
            Text("Drop a vocabulary file here")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KekosoTheme.textPrimary)
            Text("Kekoso reads: \(supportedFormats)")
                .font(.system(size: 11))
                .foregroundStyle(KekosoTheme.textSecondary)
                .multilineTextAlignment(.center)
            buttons
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .kekosoBlock(highlighted: isTargeted)
        .dropDestination(for: URL.self) { urls, _ in
            handleIncoming(urls)
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("Choose File…") { chooseFile() }
                .glassButton(emphasis: .prominent)
            // Тише главного действия: пример нужен раз в жизни словаря, а импорт — всегда.
            Button("Example File") { saveExampleFile() }
                .glassButton()
        }
    }

    private var problemsText: some View {
        Text(problems.joined(separator: "\n"))
            .font(.system(size: 12))
            .foregroundStyle(KekosoTheme.danger)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func reportText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(KekosoTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    /// Форматы для подписи зоны — из того же списка, которым `VocabularyViewLogic` отбирает
    /// файлы. Свой литерал «csv, txt» рядом с ним разошёлся бы с отказом при первом же
    /// добавлении формата, и подпись обещала бы то, чего импорт не принимает.
    private var supportedFormats: String {
        VocabularyViewLogic.supportedImportExtensions.joined(separator: ", ")
    }

    // MARK: - Приём файла

    /// Единственный вход импорта: и перетаскивание, и кнопка выбора файла. Общий путь ради
    /// одинакового отказа — панель, отвечающая на `.numbers` по-разному в зависимости от
    /// способа его подсунуть, выглядит сломанной (AC19).
    private func handleIncoming(_ urls: [URL]) {
        problems = []
        report = nil

        let outcome = VocabularyViewLogic.evaluateDrop(urls)
        if let rejection = outcome.rejectionMessage {
            problems.append(rejection)
        }

        // Отказ ничего не отменяет: `.numbers`, брошенный поверх разбираемого CSV, не имеет
        // права оборвать импорт, которого человек ждёт.
        guard let url = outcome.accepted else { return }

        request = ImportRequest(
            generation: VocabularyImportLogic.nextGeneration(after: request?.generation),
            name: url.lastPathComponent,
            work: .read(url)
        )
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK else { return }
        // Через ту же проверку, что и перетаскивание: `.plainText` пропускает файлы с чужими
        // расширениями, и отказ по ним обязан звучать так же, как на перетаскивании.
        handleIncoming(panel.urls)
    }

    /// Импорт после согласия человека на файл с неопознанной кодировкой (R22, AC18).
    ///
    /// Согласие доезжает до разбора двумя вещами сразу. Флагом — без него `parseCSV` заново
    /// получил бы ту же неопределённость и вернул тот же отказ, и кнопка показывала бы
    /// предупреждение вместо того, чтобы импортировать. И **уже полученным** итогом детектора:
    /// по тем же байтам он не изменится, а стоит второй прогон ровно столько же, сколько первый.
    ///
    /// Новое поколение — потому что это новый импорт, начатый решением человека: он обязан
    /// победить всё, что ещё летит с прошлого перетаскивания.
    private func importAnyway(_ pending: PendingImport) {
        request = ImportRequest(
            generation: VocabularyImportLogic.nextGeneration(after: request?.generation),
            name: pending.name,
            work: .parseConfirmed(pending.data, reason: pending.reason)
        )
    }

    /// Раскладывает итог фоновой работы по состоянию панели — на главном потоке и только для
    /// результата, который ещё актуален (проверка выше, в `.task`).
    ///
    /// Отказ разбора показывается вместе с именем файла: панель к этому моменту уже могла
    /// сказать что-то про другие файлы пачки, и «файл не годится» без имени оставляет
    /// человека гадать, про какой именно речь.
    private func apply(_ outcome: LoadOutcome, fileName: String) {
        // Ждать больше нечего: работа кончилась — импортом, отказом или вопросом о кодировке.
        // Пустая заявка — это ещё и «результат обогнавшей задачи не годится»: `acceptsResult`
        // сравнивает её поколение ровно с этим значением.
        request = nil

        switch outcome {
        case let .failed(message):
            problems.append(message)
        case let .needsConfirmation(data, reason):
            pendingImport = PendingImport(name: fileName, data: data, reason: reason)
        case let .parsed(.rejected(reason)):
            problems.append(Self.notImportedMessage(fileName: fileName, reason: reason))
        case let .parsed(.parsed(rows, skipped)):
            // Слияние и запись — снаружи, у владельца словаря; сюда возвращается только то,
            // что показать человеку.
            report = onParsed(ParsedFile(rows: rows, skipped: skipped))
        }
    }

    // MARK: - Что уезжает наружу

    /// Разобранный файл, каким панель отдаёт его владельцу словаря: строки, годные к слиянию,
    /// и строки, которые прочитать не удалось (R24).
    ///
    /// Пропущенные строки едут вместе с годными, а не остаются в панели: отчёт обязан
    /// перечислить все беды файла разом (R25, AC17), а собирает отчёт тот, кто делает слияние.
    nonisolated struct ParsedFile: Sendable, Equatable {
        let rows: [VocabularyLogic.ParsedRow]
        let skipped: [VocabularyLogic.SkippedRow]
    }

    // MARK: - Работа, отданная в фон

    /// Заявка на импорт: что разобрать, как назвать файл в сообщениях и каким поколением
    /// эта работа себя опознаёт.
    ///
    /// Одно значение на оба вида работы, потому что оно же служит идентификатором `.task(id:)`:
    /// два отдельных состояния означали бы два `.task`, и подтверждённый импорт исполнялся бы
    /// параллельно с недоотменённым чтением файла.
    private nonisolated struct ImportRequest: Equatable {
        let generation: Int
        /// Имя файла для сообщений: к моменту ответа человека доступ к файлу уже закрыт,
        /// а сказать, про какой файл речь, всё равно нужно.
        let name: String
        let work: ImportWork

        /// Равенство — по одному поколению. `.task(id:)` сравнивает идентификатор на каждой
        /// перерисовке, а в `parseConfirmed` лежат байты файла целиком: сравнивать мегабайты
        /// на каждый кадр незачем и не нужно — поколение затем и заведено, чтобы отличать
        /// один импорт от другого.
        static func == (lhs: ImportRequest, rhs: ImportRequest) -> Bool {
            lhs.generation == rhs.generation
        }
    }

    /// Что именно предстоит сделать вне главного потока. Рядом с заявкой, а не внутри неё:
    /// глубже одного уровня типы в проекте не вкладываются (SwiftLint `nesting`).
    private nonisolated enum ImportWork {
        /// Прочитать файл с диска и разобрать.
        case read(URL)
        /// Разобрать уже прочитанные байты: человек согласился на неопознанную кодировку
        /// (R22, AC18), и файла под рукой больше нет.
        case parseConfirmed(Data, reason: String)
    }

    // MARK: - Фоновое чтение

    /// Единственный вход в фоновую работу — оба её вида ведут к одному и тому же итогу,
    /// который панель раскладывает по состоянию в `apply(_:fileName:)`.
    private nonisolated static func perform(_ work: ImportWork) async -> LoadOutcome {
        switch work {
        case let .read(url):
            return await load(url)
        case let .parseConfirmed(data, reason):
            return .parsed(await parseAfterConfirmation(data, reason: reason))
        }
    }

    /// Итог фонового чтения файла. Всё, что здесь возвращается, `Sendable`: значение едет
    /// с фонового исполнителя на главный, где только и меняется состояние панели.
    private nonisolated enum LoadOutcome: Sendable {
        /// Файл не годится целиком; `message` — готовая строка для показа человеку.
        case failed(message: String)
        /// Кодировку определить не удалось: решение за человеком (R22, AC18). Байты едут
        /// вместе с вопросом — к моменту ответа доступ к файлу уже закрыт.
        case needsConfirmation(data: Data, reason: String)
        /// Файл прочитан и разобран.
        case parsed(VocabularyLogic.CSVParseResult)
    }

    /// Читает файл с диска и разбирает его вне главного потока.
    ///
    /// Размер спрашивается у файловой системы **до** `Data(contentsOf:)`. Файл сюда попадает
    /// отобранным только по расширению, а переименовать дамп базы или видео в `.csv` ничего
    /// не стоит; проверка после чтения защищала бы от него постфактум — сотни мегабайт уже
    /// в памяти и уже продекодированы, ровно то, ради чего заведён
    /// `VocabularyLogic.maxCSVByteCount`.
    ///
    /// `Task.detached`, а не просто `Task`: при `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
    /// обычная задача, порождённая из вьюхи, унаследовала бы главный актор — и разбор шёл бы
    /// ровно там, где рисуется интерфейс. Захватывается только `url`: состояние панели
    /// меняется потом, на главном потоке.
    private nonisolated static func load(_ url: URL) async -> LoadOutcome {
        await Task.detached(priority: .userInitiated) {
            // Парный `stop` — только при возвращённом `true`: закрытие незапрошенного доступа
            // роняет счётчик чужого, уже открытого доступа к тому же файлу (research.md
            // Pitfall 12), и следующее чтение окажется без прав.
            let isScoped = url.startAccessingSecurityScopedResource()
            defer {
                if isScoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let name = url.lastPathComponent
            if let reason = oversizeRejection(for: url) {
                return LoadOutcome.failed(message: notImportedMessage(fileName: name, reason: reason))
            }

            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                return LoadOutcome.failed(
                    message: Localized.text("Couldn’t read “\(name)”: \(error.localizedDescription)")
                )
            }

            // Детектор зовётся здесь один раз, и его итог едет в разбор готовым. Отдельный
            // вызов нужен затем, что неопознанная кодировка иначе вернулась бы обычным
            // `.rejected`, неотличимым от «файл бинарный», и вопрос «импортировать всё
            // равно?» задать было бы не по чему (R22, AC18).
            let outcome = TextEncodingDetector.decode(data)
            if case let .uncertain(reason) = outcome {
                return LoadOutcome.needsConfirmation(data: data, reason: reason)
            }

            return LoadOutcome.parsed(VocabularyLogic.parseCSV(data, decodedAs: outcome))
        }.value
    }

    /// Разбор по согласию человека — тоже вне главного потока.
    private nonisolated static func parseAfterConfirmation(
        _ data: Data,
        reason: String
    ) async -> VocabularyLogic.CSVParseResult {
        await Task.detached(priority: .userInitiated) {
            VocabularyLogic.parseCSV(
                data,
                decodedAs: .uncertain(reason: reason),
                acceptingUncertainEncoding: true
            )
        }.value
    }

    /// Размер файла — из файловой системы, а не из прочитанных байтов.
    ///
    /// `nil` и там, где размер узнать не удалось (том без атрибута, гонка с удалением):
    /// гадать про размер нельзя, а вторым рубежом остаётся та же проверка внутри `parseCSV`.
    private nonisolated static func oversizeRejection(for url: URL) -> String? {
        guard let byteCount = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return nil
        }
        return VocabularyLogic.oversizeRejection(forByteCount: byteCount)
    }

    /// Один вид отказа на оба рубежа: и на предел размера до чтения, и на отказ разбора.
    private nonisolated static func notImportedMessage(fileName: String, reason: String) -> String {
        "“\(fileName)” was not imported. \(reason)"
    }

    /// Отказ от импорта после предупреждения о кодировке — тоже новость, а не тишина:
    /// диалог закрылся, и без строки под зоной приёма экран выглядит так, будто импорт
    /// прошёл.
    private func cancelPendingImport(_ pending: PendingImport) {
        problems.append("“\(pending.name)” was not imported.")
    }

    // MARK: - Файл-пример (R17, AC23)

    /// Пишет пример на диск. `try?` здесь запрещён: полный диск, том только для чтения
    /// и отозванные права выглядят для человека одинаково — как ничего не произошло, —
    /// и молчаливый отказ он трактует как поломку приложения (тот же приём, что
    /// `TranscribeExportActions.exportTranscript`).
    private func saveExampleFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = VocabularyExample.defaultFileName
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        problems = []
        do {
            // Байты как есть (UTF-8 без BOM): пример обязан вернуться в эту же панель без
            // единой догадки о кодировке (AC23), а перекодирование через `String.write`
            // добавило бы к нему то, чего в `VocabularyExample.data` нет.
            try VocabularyExample.data.write(to: url, options: .atomic)
            report = Localized.text("Example file saved as “\(url.lastPathComponent)”.")
        } catch {
            report = nil
            problems = [Localized.text("Couldn’t save the example file: \(error.localizedDescription)")]
        }
    }

    // MARK: - Состояние предупреждения

    /// Файл, по которому задан вопрос о кодировке. Байты держатся в памяти намеренно:
    /// к моменту ответа человека доступ к security-scoped ресурсу уже закрыт, и читать
    /// файл заново было бы не по чему.
    private struct PendingImport {
        let name: String
        let data: Data
        let reason: String
    }

    /// `.alert` требует `Binding<Bool>`, а состояние здесь — сам ожидающий файл: два
    /// отдельных `@State` рассинхронизировались бы при закрытии диалога мимо кнопок
    /// (Escape, смена окна).
    private var encodingWarningPresented: Binding<Bool> {
        Binding(
            get: { pendingImport != nil },
            set: { presented in
                if !presented {
                    pendingImport = nil
                }
            }
        )
    }

    /// Заголовок предупреждения. Называет положение дел, а не команду: подробности и то,
    /// что делать, приходят из `TextEncodingDetector` строкой `reason`.
    private static var encodingWarningTitle: String {
        Localized.text("Couldn’t detect the file’s encoding")
    }
}

#Preview("Vocabulary import") {
    VocabularyImportPanel { _ in nil }
        .padding(28)
        .frame(width: 560)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
