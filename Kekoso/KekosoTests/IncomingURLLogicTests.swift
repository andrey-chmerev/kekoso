import Foundation
import Testing
@testable import Kekoso

@Suite("Открытие файлов из Finder")
struct IncomingURLLogicTests {
    @Test("Старая ссылка покупки и веб-ссылка не мешают открыть файлы в исходном порядке")
    func onlyLocalFiles() throws {
        let first = URL(fileURLWithPath: "/tmp/first.m4a")
        let second = URL(fileURLWithPath: "/tmp/second.mp4")
        let old = try #require(URL(string: "kekoso://activate?sale=obsolete"))
        let web = try #require(URL(string: "https://example.com"))
        #expect(IncomingURLLogic.files(in: [first, old, web, second]) == [first, second])
        #expect(IncomingURLLogic.files(in: [old, web]).isEmpty)
        #expect(IncomingURLLogic.files(in: []).isEmpty)
    }
}
