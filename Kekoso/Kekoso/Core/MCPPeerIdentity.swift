//
//  MCPPeerIdentity.swift
//  Kekoso
//

import Darwin
import Foundation
import Security

/// Проверка того, кто на самом деле подключился к сокету MCP (R5a).
///
/// Прав каталога `0700` для этого недостаточно: у активного пользователя Claude Code обычно
/// крутится несколько чужих MCP-серверов с произвольным кодом, и все они — тот же UID
/// (research.md, Pitfall 18). Поэтому здесь два независимых барьера, оба нужны разом:
/// `getpeereid` на совпадение UID (дёшево, отсекает почти всё) и код подписи подключившегося
/// на нашу команду разработки (дороже, но именно он отличает Kekoso от соседского MCP-сервера
/// с тем же UID и теми же правами каталога).
///
/// Сверяется audit token принятого соединения, а не pid: у `SecCodeCopyGuestWithAttributes`
/// по pid известна гонка переиспользования pid (research.md, план — Decision Log), тогда как
/// `kSecGuestAttributeAudit` идентифицирует именно тот процесс, что был на другом конце сокета
/// в момент `accept`, — тот же audit token не может смениться на владельца другого pid.
nonisolated enum MCPPeerIdentity {
    /// Используем реальную подпись запущенного приложения, в том числе после экспорта и
    /// повторной подписи. Без команды (например, Sign to Run Locally) доступ к MCP закрыт.
    private static let signingTeam: String? = {
        var current: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &current) == errSecSuccess, let current,
              SecCodeCopyStaticCode(current, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                  == errSecSuccess,
              let fields = info as? [String: Any] else { return nil }
        return fields[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// В строку требования допускаем только Team ID из десяти латинских букв и цифр.
    static func peerRequirement(for team: String?) throws -> String {
        guard let team, team.utf8.count == 10,
              team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else {
            throw VerificationError.signingTeamUnavailable
        }
        return #"anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#
    }

    /// Что именно не прошло проверку — отдельный кейс на каждый барьер, а не общая ошибка
    /// на все причины: в логе отказа должно быть видно, UID подвёл или подпись.
    enum VerificationError: Error {
        case signingTeamUnavailable
        case peerCredentialsUnavailable(errno: Int32)
        case uidMismatch(peer: uid_t, expected: uid_t)
        case auditTokenUnavailable(errno: Int32)
        case guestLookupFailed(status: OSStatus)
        case requirementCreationFailed(status: OSStatus)
        case codeSignatureRejected(status: OSStatus)
    }

    /// Проверяет одно принятое соединение целиком. Вызывать один раз сразу после `accept`,
    /// не на каждом сообщении провода: обе проверки завязаны на состояние процесса на момент
    /// установления соединения, а не на содержимое конкретного кадра.
    static func verify(
        fd: Int32,
        expectedUID: uid_t = getuid()
    ) throws {
        let peer = try peerUID(fd: fd)
        guard peer == expectedUID else {
            throw VerificationError.uidMismatch(peer: peer, expected: expectedUID)
        }
        let token = try auditToken(fd: fd)
        try verifyCodeSignature(auditToken: token)
    }

    private static func peerUID(fd: Int32) throws -> uid_t {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else {
            throw VerificationError.peerCredentialsUnavailable(errno: errno)
        }
        return uid
    }

    /// `getsockopt(..., LOCAL_PEERTOKEN, ...)` — расширение Darwin для `AF_UNIX`-сокетов,
    /// которое отдаёт audit token собеседника напрямую от ядра, без похода через pid.
    private static func auditToken(fd: Int32) throws -> Data {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        let result = withUnsafeMutableBytes(of: &token) { rawPointer in
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, rawPointer.baseAddress, &length)
        }
        guard result == 0 else {
            throw VerificationError.auditTokenUnavailable(errno: errno)
        }
        return withUnsafeBytes(of: token) { Data($0) }
    }

    /// `kSecGuestAttributeAudit` вместо `kSecGuestAttributePid` — единственный путь опознать
    /// код по audit token, минуя гонку переиспользования pid, о которой предупреждает план.
    private static func verifyCodeSignature(auditToken: Data) throws {
        let attributes = [kSecGuestAttributeAudit: auditToken as CFData] as CFDictionary
        var guestCode: SecCode?
        let guestStatus = SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &guestCode)
        guard guestStatus == errSecSuccess, let guestCode else {
            throw VerificationError.guestLookupFailed(status: guestStatus)
        }

        // `anchor apple generic` — цепочка обязана вести к корню Apple (как у любого кода,
        // выпущенного через их инструментарий подписи); `subject.OU` — это ровно то поле
        // сертификата, где Apple печатает Team ID разработчика, а не имя команды или продукта.
        let requirementText = try peerRequirement(for: signingTeam)
        var requirement: SecRequirement?
        let requirementStatus = SecRequirementCreateWithString(
            requirementText as CFString, SecCSFlags(), &requirement
        )
        guard requirementStatus == errSecSuccess, let requirement else {
            throw VerificationError.requirementCreationFailed(status: requirementStatus)
        }

        let validityStatus = SecCodeCheckValidity(guestCode, SecCSFlags(), requirement)
        guard validityStatus == errSecSuccess else {
            throw VerificationError.codeSignatureRejected(status: validityStatus)
        }
    }
}
