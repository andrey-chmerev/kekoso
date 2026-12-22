//
//  MCPStdio.swift
//  KekosoMCP
//

import Darwin
import Foundation
import KekosoMCPKit

/// Тонкая обвязка `MCPLineBuffer`/`MCPStdoutWriter` над реальными файловыми дескрипторами
/// процесса. Вся логика, которую стоит проверять тестом, живёт в `KekosoMCPKit`
/// (`MCPStdioLogic.swift`) — этот файл только подставляет туда настоящие `stdin`/`stdout`,
/// потому что тестовая цель приложения не линкует таргет хелпера и не может дотянуться
/// до кода, оставленного только здесь.
public enum MCPStdio {
    /// Асинхронный поток строк stdin, собираемых конкурентно с исполнением уже принятых
    /// запросов.
    ///
    /// Почему отдельный `Thread`, а не `Task`: чтение блокирующее — `FileHandle.availableData`
    /// не возвращается, пока с другого конца канала не появятся байты или клиент не закроет
    /// поток. У кооперативного пула Swift Concurrency число потоков ограничено числом ядер;
    /// заблокировать один из них на неопределённое время значит рано или поздно исчерпать
    /// пул и подвесить все задачи процесса, включая обработку уже читаемых строк — то есть
    /// саму отмену, ради которой это чтение обязано идти параллельно долгой работе.
    /// Отдельный `Thread` платит за блокировку своим временем, а не чужим.
    public static func standardInputLines(from handle: FileHandle = .standardInput) -> AsyncStream<String> {
        AsyncStream { continuation in
            let thread = Thread {
                var buffer = MCPLineBuffer()
                while true {
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { break }
                    for line in buffer.append(chunk) {
                        continuation.yield(line)
                    }
                }
                continuation.finish()
            }
            thread.name = "app.kekoso.kekoso-mcp.stdin-reader"
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    /// Единственный писатель stdout процесса. Ровно один экземпляр на всё время жизни
    /// процесса — гарантия FIFO из `MCPStdoutWriter` держится на том, что кадры проходят
    /// через один и тот же actor, а не на предположении, что кто-то не создаст второй.
    public static let stdout = MCPStdoutWriter(attemptWrite: writeOnce)

    /// Кодирует сообщение в JSON, добавляет перевод строки и отдаёт единственному писателю
    /// stdout. Та самая пара действий, которую обязан выполнить каждый, кто вообще что-то
    /// пишет клиенту, — здесь, а не отдельной копией в каждом вызывающем: разъехавшись,
    /// копии разъедутся именно в обрамлении кадра, то есть в том, что ломает транспорт молча.
    ///
    /// Ошибка кодирования и ошибка записи одинаково проглатываются: писать в stdout сообщение
    /// о том, что не удалось записать в stdout, бессмысленно, а падать — значит уронить сессию
    /// целиком из-за одного кадра. Диагностика такого рода живёт в stderr и в журнале вызовов
    /// приложения.
    ///
    /// Имя `writeFrame`, а не `write`: короткое имя внутри этого же типа затеняет POSIX-`write`,
    /// которым пишет `writeOnce` ниже, — и компилятор ловит это не как коллизию, а как попытку
    /// позвать метод экземпляра из статического контекста.
    static func writeFrame(_ message: some Encodable) async {
        guard var frame = try? MCPValue.encoder.encode(message) else { return }
        frame.append(0x0A)
        try? await stdout.send(frame)
    }

    /// Одна попытка `write(2)` в stdout — синхронная, с собственным повтором при `EINTR`.
    /// Дальше по стеку `MCPStdoutWriter.send` вызывает её без единой точки приостановки
    /// между попытками одного кадра — см. doc-комментарий `MCPStdoutWriter` о том, почему
    /// это условие критично, а не просто аккуратность.
    ///
    /// `nonisolated` явно: ссылка на эту функцию попадает в инициализатор `stdout` статического
    /// свойства ниже, а инициализирующее выражение статического свойства компилятор проверяет
    /// вне изоляции актора, унаследованной типом `MCPStdio` по умолчанию проекта — без пометки
    /// это было бы предупреждением REV-18, хотя сам `write(2)` не трогает ничего изолированного
    /// главным актором вовсе.
    private nonisolated static func writeOnce(_ buffer: UnsafeRawBufferPointer) throws -> Int {
        guard let base = buffer.baseAddress, !buffer.isEmpty else { return 0 }
        while true {
            let result = write(STDOUT_FILENO, base, buffer.count)
            if result >= 0 { return result }
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
