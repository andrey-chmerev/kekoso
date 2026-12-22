//
//  MCPDestructiveTools.swift
//  Kekoso
//

import Foundation
import KekosoMCPKit

/// Обработчик двух разрушающих инструментов каталога (R11): `vocabulary_remove`, `model_remove`.
/// Оба помечены в `MCPToolCatalogue` как `requiresUserInteraction: true`, и этот тип — их
/// единственная реализация: вызов не удаляет ничего сам, а кладёт заявку в `MCPConfirmationQueue` —
/// фактическое удаление происходит только тогда, когда человек нажимает «подтвердить» в окне Kekoso
/// (см. doc-комментарий очереди).
///
/// Ни у одного из двух инструментов нет поля `id` в схеме (`vocabulary_remove` принимает только
/// `{word}`, `model_remove` — только `{identifier}`) — единственный способ агенту переспросить
/// исход уже поданной заявки — вызвать тот же инструмент с теми же аргументами ещё раз (REV-2).
/// Поэтому `run` возвращает не всегда `.awaitingConfirmation`: пока заявка на ту же цель
/// (`MCPConfirmationQueue.submit*` уже дедуплицирует её сама) ещё не решена — да, но как только
/// человек подтвердил, отклонил, или заявка истекла по TTL, повторный вызов с теми же аргументами
/// возвращает `.text`/`.failed` с явным исходом вместо второго «ожидания» (см. `outcome(forSubmittedID:summary:)`).
///
/// **Этот тип не держит ссылки ни на `VocabularyEditing`, ни на `ModelStore` — и это единственная
/// причина, по которой удаление в обход подтверждения структурно невозможно, а не запрещено
/// только договорённостью «`run` не должен звать `remove` напрямую».** Вот в чём разница и
/// почему она важна: mcp-server-kubernetes (CVE-2026-46519) держал ту же самую защиту — фильтр
/// на разрушающие инструменты — рядом с исполнением, а не внутри его единственного пути:
/// проверка стояла на выдаче `tools/list`, а сама возможность выполнить действие оставалась
/// достижимой напрямую через `tools/call`, в обход списка. Если бы этот тип получил `remove(_:)`
/// как параметр конструктора «на всякий случай» (например, чтобы самому решить, разрешено ли
/// действие, и потом вызвать его), любая забытая или обойдённая проверка внутри `run` открыла бы
/// ровно ту же дыру — компилятор пропустил бы прямой вызов `vocabulary.remove(word:)` в обход
/// заявки, и единственной защитой снова была бы память автора кода при следующей правке. Вместо
/// этого возможность звать `remove` в принципе существует только внутри `MCPConfirmationQueue`
/// (`perform(_:)`, `private`), и она вызывается ровно из одного места — `confirm(id:)`,
/// достижимого только после того, как заявка прошла через `MCPConfirmationLogic` и стала
/// `.confirmed`. `MCPDestructiveTools` физически не может дотянуться до удаления в обход этого
/// пути — не потому, что не должен, а потому, что у него просто нет для этого вызова.
///
/// Своя реализация `MCPToolHandling`, а не расширение `MCPToolService` — та же причина, что и
/// у `MCPLibraryTools` (см. её doc-комментарий): диспетчер не должен расти свитчем на каждый
/// новый инструмент.
@MainActor
struct MCPDestructiveTools: MCPToolHandling {
    /// Два имени инструмента, за которые отвечает этот обработчик — тот же приём и та же
    /// причина, что и `MCPLibraryTools.handledTools`: `canHandle` и `run` обязаны соглашаться.
    private static let handledTools: Set<String> = ["vocabulary_remove", "model_remove"]

    private let queue: MCPConfirmationQueue

    /// `knownModels` — только для разрешения присланного `identifier` в `ModelDescriptor` перед
    /// подачей заявки (чтение каталога, не удаление) и для честного сообщения об опечатке —
    /// тот же дефолт и та же причина, что у `MCPLibraryTools.knownModels`.
    private let knownModels: [ModelDescriptor]

    init(queue: MCPConfirmationQueue, knownModels: [ModelDescriptor] = ModelCatalogue.all) {
        self.queue = queue
        self.knownModels = knownModels
    }

    func canHandle(tool: String) -> Bool {
        Self.handledTools.contains(tool)
    }

    func run(
        _ request: MCPWireRequest,
        progress: @escaping @Sendable (MCPWireProgress) -> Void
    ) async -> MCPToolOutcome {
        switch request.tool {
        case "vocabulary_remove":
            return runVocabularyRemove(request)
        case "model_remove":
            return runModelRemove(request)
        default:
            // Недостижимо, пока `canHandle` и `handledTools` согласованы (см. их doc-комментарий) —
            // честное сообщение вместо `fatalError`, если это когда-нибудь разойдётся.
            return .failed(MCPToolError("MCPDestructiveTools cannot handle tool \"\(request.tool)\"."))
        }
    }

    // MARK: - vocabulary_remove

    /// Пачка — обычный случай, а не особый: одно слово приходит списком из одного.
    ///
    /// Пустой список отклоняется, а не проходит молча: заявка «удалить ничего», которую человек
    /// подтверждает, — бессмысленное действие, а агент, приславший пустой массив, ошибся
    /// и обязан узнать об этом сразу.
    private func runVocabularyRemove(_ request: MCPWireRequest) -> MCPToolOutcome {
        guard let raw = request.arguments["words"]?.array else {
            return .failed(MCPToolError("vocabulary_remove requires a \"words\" array of strings."))
        }
        let words = raw.compactMap(\.string)
        guard words.count == raw.count else {
            return .failed(MCPToolError("Every element of \"words\" must be a string."))
        }
        guard !words.isEmpty else {
            return .failed(MCPToolError("\"words\" must contain at least one word to remove."))
        }
        let (id, summary) = queue.submitVocabularyRemoval(words: words)
        return outcome(forSubmittedID: id, summary: summary)
    }

    // MARK: - model_remove

    private func runModelRemove(_ request: MCPWireRequest) -> MCPToolOutcome {
        guard let identifier = request.arguments["identifier"]?.string else {
            return .failed(MCPToolError("model_remove requires an \"identifier\" string argument."))
        }
        guard let model = knownModels.first(where: { $0.identifier == identifier }) else {
            return .failed(MCPToolError(
                "Unknown model identifier \"\(identifier)\". Call models_list to see available identifiers."
            ))
        }
        let (id, summary) = queue.submitModelRemoval(model)
        return outcome(forSubmittedID: id, summary: summary)
    }

    // MARK: - Опрос без выделенного инструмента (REV-2)

    /// Ни `vocabulary_remove`, ни `model_remove` не несут поля `id` в схеме (см. doc-комментарий
    /// `MCPConfirmationQueue.Target`) — единственный способ агенту переспросить исход уже
    /// поданной заявки — вызвать тот же инструмент с теми же аргументами ещё раз.
    /// `MCPConfirmationQueue.submit*` уже вернул либо ту же заявку (`pending`), либо тот же `id`
    /// вместе с явным текстом статуса (`confirmed`/`denied`/`expired`) — здесь остаётся только
    /// перевести это в `MCPToolOutcome`, которого ждёт диспетчер:
    /// - `.pending` — по-прежнему `.awaitingConfirmation`, действие не выполнено;
    /// - `.confirmed` — действие выполнено, это успешный текстовый исход, а не ожидание;
    /// - `.denied`/`.expired`/`.unknown` — действие не выполнено и не будет само по себе,
    ///   агент должен прочитать текст и решить, создавать ли заявку заново.
    private func outcome(forSubmittedID id: UUID, summary: String) -> MCPToolOutcome {
        switch queue.status(of: id) {
        case .pending:
            return .awaitingConfirmation(id: id, summary: summary)
        case .confirmed:
            return .text(summary, structured: nil)
        case .denied, .expired, .unknown:
            return .failed(MCPToolError(summary))
        }
    }
}
