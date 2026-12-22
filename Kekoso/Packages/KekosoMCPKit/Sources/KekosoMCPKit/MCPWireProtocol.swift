//
//  MCPWireProtocol.swift
//  KekosoMCPKit
//

import Foundation

/// Кто зовёт инструмент — не для авторизации (провод локальный, доверенный), а чтобы
/// журнал вызовов различал агентов, когда на машине запущено несколько MCP-клиентов сразу.
public nonisolated struct MCPClientInfo: Codable, Sendable, Hashable {
    public let name: String
    public let version: String?

    public init(name: String, version: String? = nil) {
        self.name = name
        self.version = version
    }
}

/// Запрос на вызов инструмента, отправляемый хелпером `kekoso-mcp` работающему приложению.
///
/// `protocolVersion` летит в **каждом** запросе, а не только в отдельном рукопожатии первым
/// сообщением: Sparkle подменяет `.app` целиком, и следующий запуск хелпера может унаследовать
/// открытый сокет от процесса, который переживил обновление наполовину. Проверка на каждый
/// запрос, а не один раз при коннекте, ловит и тот редкий случай, когда версию поменяли
/// приложению уже после установления соединения (см. doc-комментарий `KekosoMCPKit.wireProtocolVersion`).
public nonisolated struct MCPWireRequest: Codable, Sendable, Hashable {
    /// Версия формата провода, которую знает хелпер — сверяется с `KekosoMCPKit.wireProtocolVersion`
    /// приложения через `MCPWireVersionLogic.validate`.
    public let protocolVersion: Int

    /// Имя агента → в журнал вызовов.
    public let clientInfo: MCPClientInfo

    public let tool: String
    public let arguments: MCPValue

    /// Собственный идентификатор провода, отдельный от `MCPRequestID` внешнего JSON-RPC:
    /// хелпер отвечает клиенту по `MCPRequestID`, а с приложением сверяется по `requestID`
    /// провода — эти два идентификатора живут в разных пространствах имён и совпадать не обязаны.
    public let requestID: String

    public init(
        protocolVersion: Int = KekosoMCPKit.wireProtocolVersion,
        clientInfo: MCPClientInfo,
        tool: String,
        arguments: MCPValue,
        requestID: String
    ) {
        self.protocolVersion = protocolVersion
        self.clientInfo = clientInfo
        self.tool = tool
        self.arguments = arguments
        self.requestID = requestID
    }
}

/// Прогресс долгого вызова (например, транскрибация большого файла) — идёт по проводу
/// отдельными кадрами между запросом и финальным `MCPWireResponse`, тем же `requestID`.
public nonisolated struct MCPWireProgress: Codable, Sendable, Hashable {
    public let requestID: String

    /// Доля выполнения в диапазоне `[0, 1]` — тот же смысл, что и колбэк `FileTranscribing.transcribe`,
    /// который чаще всего и стоит источником этих кадров.
    public let fraction: Double
    public let message: String?

    public init(requestID: String, fraction: Double, message: String? = nil) {
        self.requestID = requestID
        self.fraction = fraction
        self.message = message
    }
}

/// Ответ приложения на `MCPWireRequest`.
///
/// `result`/`error` собраны в один `Outcome`, а не в два независимых `Optional`-поля — та же
/// причина, что и у `MCPResponse.Outcome`: спецификация провода (наша собственная) требует
/// ровно одно из двух, и раздельные поля допустили бы состояние «оба сразу» или «ни одного»,
/// которое пришлось бы объяснять через `precondition` вместо того, чтобы тип исключил его сам.
public nonisolated struct MCPWireResponse: Sendable, Hashable {
    public enum Outcome: Sendable, Hashable {
        case result(MCPValue)
        case error(MCPWireError)
    }

    public let requestID: String
    public let outcome: Outcome

    public init(requestID: String, outcome: Outcome) {
        self.requestID = requestID
        self.outcome = outcome
    }

    public static func result(requestID: String, _ value: MCPValue) -> MCPWireResponse {
        MCPWireResponse(requestID: requestID, outcome: .result(value))
    }

    public static func failure(requestID: String, _ error: MCPWireError) -> MCPWireResponse {
        MCPWireResponse(requestID: requestID, outcome: .error(error))
    }
}

extension MCPWireResponse: Codable {
    private enum CodingKeys: String, CodingKey {
        case requestID, result, error
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try container.decode(String.self, forKey: .requestID)
        let hasResult = container.contains(.result)
        let hasError = container.contains(.error)
        switch (hasResult, hasError) {
        case (true, false):
            outcome = .result(try container.decode(MCPValue.self, forKey: .result))
        case (false, true):
            outcome = .error(try container.decode(MCPWireError.self, forKey: .error))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .result,
                in: container,
                debugDescription: "Ответ провода обязан нести либо result, либо error, но не оба и не ни одного"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requestID, forKey: .requestID)
        switch outcome {
        case .result(let value): try container.encode(value, forKey: .result)
        case .error(let wireError): try container.encode(wireError, forKey: .error)
        }
    }
}

/// Ошибки самого провода — не JSON-RPC (для этого есть `MCPError`), а того, что стоит
/// уровнем ниже: договорённости хелпера и приложения друг с другом.
public nonisolated enum MCPWireError: Sendable, Hashable, Error {
    /// Хелпер и приложение расходятся в версии формата провода. Типизированный, а не общий
    /// `internalError`, ровно потому, что читатель этого кейса — не разработчик в логах,
    /// а хелпер, который обязан вместо разбора чужого формата сразу сказать клиенту, что делать.
    case versionMismatch(helper: Int, app: Int)

    /// Заголовок кадра объявил длину тела больше `MCPWireFraming.maxFrameLength` — кадр
    /// отвергнут по одному заголовку, до попытки прочитать или выделить память под тело.
    case frameTooLarge(declared: Int, limit: Int)
}

extension MCPWireError: Codable {
    private enum Kind: String, Codable {
        case versionMismatch, frameTooLarge
    }

    private enum CodingKeys: String, CodingKey {
        case kind, helper, app, declared, limit
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .versionMismatch:
            self = .versionMismatch(
                helper: try container.decode(Int.self, forKey: .helper),
                app: try container.decode(Int.self, forKey: .app)
            )
        case .frameTooLarge:
            self = .frameTooLarge(
                declared: try container.decode(Int.self, forKey: .declared),
                limit: try container.decode(Int.self, forKey: .limit)
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .versionMismatch(let helper, let app):
            try container.encode(Kind.versionMismatch, forKey: .kind)
            try container.encode(helper, forKey: .helper)
            try container.encode(app, forKey: .app)
        case .frameTooLarge(let declared, let limit):
            try container.encode(Kind.frameTooLarge, forKey: .kind)
            try container.encode(declared, forKey: .declared)
            try container.encode(limit, forKey: .limit)
        }
    }
}

extension MCPWireError: LocalizedError {
    /// Текст обязан прямо сказать человеку, что делать: stdio-серверы Claude Code не
    /// переподключаются автоматически при рассинхроне версий, значит на разборе застрянет
    /// не только этот вызов, а вся сессия — и молчаливое зависание тут хуже громкой ошибки.
    public var errorDescription: String? {
        switch self {
        case .versionMismatch(let helper, let app):
            return "Kekoso MCP wire protocol mismatch (helper v\(helper), app v\(app)). " +
                "Restart the Kekoso MCP server — quit and relaunch your AI client so it spawns kekoso-mcp again."
        case .frameTooLarge(let declared, let limit):
            return "Kekoso MCP frame of \(declared) bytes exceeds the \(limit)-byte limit and was rejected."
        }
    }
}

/// Кадр отмены — хелпер шлёт его приложению немедленно по получении `notifications/cancelled`
/// от MCP-клиента (R7, AC5). Летит **новым** соединением, а не тем же, на котором ушёл
/// исходный запрос: то соединение занято блокирующим `MCPSocketClient.readResponse`, который
/// не вернётся, пока не придёт финальный `MCPWireResponse` — если бы отмена ждала того же
/// сокета, она физически не смогла бы обогнать работу, которую как раз должна прервать.
///
/// `protocolVersion` несёт по той же причине, что и `MCPWireRequest.protocolVersion` (см. её
/// doc-комментарий) — версия провода сверяется на каждом кадре, а не один раз при рукопожатии.
public nonisolated struct MCPWireCancellation: Codable, Sendable, Hashable {
    public let protocolVersion: Int

    /// Тот же `requestID`, что и у `MCPWireRequest`, который эта отмена обязана остановить —
    /// одно значение на все три границы провода (см. doc-комментарий `MCPCallProxy` о том, что
    /// оно же приходит из `notifications/cancelled` после канонизации).
    public let requestID: String

    public init(protocolVersion: Int = KekosoMCPKit.wireProtocolVersion, requestID: String) {
        self.protocolVersion = protocolVersion
        self.requestID = requestID
    }
}

/// Различающий конверт входящих кадров хелпера — симметрия `MCPWireOutboundFrame` в обратную
/// сторону провода. До этого конверта приложение видело в каждом кадре ровно один вид тела
/// (`MCPWireRequest`) и декодировало его напрямую; введение кадра отмены без общего
/// дискриминатора означало бы либо duck-typing по набору полей (тот же довод, которым
/// `MCPWireOutboundFrame` уже объясняет, почему это ловушка — первое же общее поле между
/// `MCPWireRequest` и `MCPWireCancellation`, а оба уже делят `protocolVersion` и вложенное
/// поле `requestID`, тихо сломало бы различение), либо неявную попытку декодировать оба типа
/// по очереди, которая не сообщает вызывающему, какой из двух видов кадра перед ним, пока не
/// попробует оба. Явный `kind` решает это на одном поле, до разбора остального тела.
public nonisolated enum MCPWireInboundFrame: Sendable, Hashable {
    case request(MCPWireRequest)
    case cancellation(MCPWireCancellation)
}

extension MCPWireInboundFrame: Codable {
    private enum Kind: String, Codable {
        case request, cancellation
    }

    private enum CodingKeys: String, CodingKey {
        case kind, payload
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .request:
            self = .request(try container.decode(MCPWireRequest.self, forKey: .payload))
        case .cancellation:
            self = .cancellation(try container.decode(MCPWireCancellation.self, forKey: .payload))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .request(let request):
            try container.encode(Kind.request, forKey: .kind)
            try container.encode(request, forKey: .payload)
        case .cancellation(let cancellation):
            try container.encode(Kind.cancellation, forKey: .kind)
            try container.encode(cancellation, forKey: .payload)
        }
    }
}

/// Различающий конверт исходящих кадров сервера — по этому же кадрированному потоку
/// (`MCPWireFraming`) идут вперемешку кадры прогресса и ровно один финальный кадр ответа на
/// каждый запрос, и читающая сторона обязана знать, какой из двух перед ней, **до** того как
/// пытаться его разобрать. Дискриминатор `kind` во вложенном поле, а не duck-typing по набору
/// полей самих `MCPWireProgress`/`MCPWireResponse`: у этих двух типов сегодня нет пересекающихся
/// обязательных полей, но опираться на это молча означало бы, что первое же добавленное общее
/// поле в любом из них тихо сломает различение кадров, не выдав ни одной ошибки на месте.
public nonisolated enum MCPWireOutboundFrame: Sendable, Hashable {
    case progress(MCPWireProgress)
    case response(MCPWireResponse)
}

extension MCPWireOutboundFrame: Codable {
    private enum Kind: String, Codable {
        case progress, response
    }

    private enum CodingKeys: String, CodingKey {
        case kind, payload
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .progress:
            self = .progress(try container.decode(MCPWireProgress.self, forKey: .payload))
        case .response:
            self = .response(try container.decode(MCPWireResponse.self, forKey: .payload))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .progress(let progress):
            try container.encode(Kind.progress, forKey: .kind)
            try container.encode(progress, forKey: .payload)
        case .response(let response):
            try container.encode(Kind.response, forKey: .kind)
            try container.encode(response, forKey: .payload)
        }
    }
}

/// Сверка версии провода — чистое решение без побочных эффектов, чтобы «пропустить/отвергнуть»
/// проверялось тестом без живого сокета. `requestVersion` — то, что заявил хелпер в запросе;
/// `knownVersion` — то, что знает читающая сторона о себе (по умолчанию — текущее приложение).
public nonisolated enum MCPWireVersionLogic {
    public static func validate(
        requestVersion: Int,
        knownVersion: Int = KekosoMCPKit.wireProtocolVersion
    ) throws {
        guard requestVersion == knownVersion else {
            throw MCPWireError.versionMismatch(helper: requestVersion, app: knownVersion)
        }
    }
}

/// Кадрирование провода — длина-префикс, а не разделитель строкой.
///
/// Тело кадра — сериализованный `MCPWireRequest`/`MCPWireResponse`/`MCPWireProgress`, но их
/// JSON вторичен для выбора формата кадра: главное, что тело почти всегда несёт произвольный
/// текст расшифровки, в котором переводы строк есть постоянно. Разделитель `"\n"` разрезал бы
/// такое тело посередине и уронил бы кадр молча по первому попавшемуся символу внутри самой
/// расшифровки; длина-префикс не зависит от содержимого тела вовсе.
public nonisolated enum MCPWireFraming {
    /// Ширина префикса длины в байтах — big-endian `UInt32` собирается и разбирается вручную
    /// побайтово, а не через `withUnsafeBytes`/`load(as:)`: срез `Data` не гарантирует
    /// выравнивание по границе, на которое рассчитывает небезопасная загрузка примитива.
    static let headerLength = 4

    /// Разумный потолок тела кадра. Транскрипт многочасовой записи — это несколько мегабайт
    /// текста; 64 МиБ — щедрый запас поверх этого с большим отрывом, но конечный: кадр,
    /// объявивший длину сверх потолка, отвергается по одному только заголовку, не выделяя
    /// память под тело по слову присланного отправителем числа. Без этой проверки
    /// испорченный или враждебный отправитель четырьмя байтами закажет `Data` в несколько
    /// гигабайт, которых заголовок ещё не подтвердил, что тело вообще содержит.
    public static let maxFrameLength = 64 * 1024 * 1024

    /// Кодирует тело в кадр: 4 байта длины (big-endian) + тело как есть.
    public static func encode(_ payload: Data) -> Data {
        let length = UInt32(payload.count)
        var frame = Data([
            UInt8((length >> 24) & 0xFF),
            UInt8((length >> 16) & 0xFF),
            UInt8((length >> 8) & 0xFF),
            UInt8(length & 0xFF)
        ])
        frame.append(payload)
        return frame
    }

    /// Пытается вынуть один полный кадр из головы накопленного буфера.
    ///
    /// Чистая функция без собственного состояния: получает весь буфер, накопленный к этому
    /// моменту из сокета, и решает один из трёх исходов. Владение самим буфером между чтениями
    /// сокета — забота сетевого кода вне этого файла; здесь — только решение о его содержимом.
    ///
    /// - Returns: `nil`, если кадр ещё не дописан целиком (не хватает данных даже на
    ///   заголовок, либо заголовок есть, но тело недописано) — вызывающий обязан сохранить
    ///   переданный `buffer` целиком и повторить попытку после следующей порции с сокета.
    ///   Иначе — тело кадра и остаток буфера после него (может содержать начало следующего
    ///   кадра, если оба пришли одним чтением сокета).
    /// - Throws: `MCPWireError.frameTooLarge`, если заголовок уже объявил длину тела больше
    ///   `maxFrameLength` — до того, как пытаться прочитать или выделить память под тело.
    public static func extractFrame(from buffer: Data) throws -> (payload: Data, remainder: Data)? {
        guard buffer.count >= headerLength else { return nil }
        let header = Array(buffer.prefix(headerLength))
        let length = Int(UInt32(header[0]) << 24 | UInt32(header[1]) << 16 | UInt32(header[2]) << 8 | UInt32(header[3]))
        guard length <= maxFrameLength else {
            throw MCPWireError.frameTooLarge(declared: length, limit: maxFrameLength)
        }
        let totalLength = headerLength + length
        guard buffer.count >= totalLength else { return nil }
        let bodyStart = buffer.index(buffer.startIndex, offsetBy: headerLength)
        let bodyEnd = buffer.index(buffer.startIndex, offsetBy: totalLength)
        return (buffer.subdata(in: bodyStart..<bodyEnd), buffer.subdata(in: bodyEnd..<buffer.endIndex))
    }
}
