import Foundation
import Testing
@testable import RayDesk

@Test func sessionLogRotatesCompleteLinesAndFlushesInOrder() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let writer = SessionLog(url: url, limit: 20)
    let previous = url.appendingPathExtension("1")
    defer {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: previous)
    }
    writer.append("first")
    writer.append("second")
    writer.flush()
    #expect(try String(contentsOf: previous, encoding: .utf8).hasSuffix(" first\n"))
    #expect(try String(contentsOf: url, encoding: .utf8).hasSuffix(" second\n"))
    writer.append("third")
    writer.flush()
    #expect(try String(contentsOf: previous, encoding: .utf8).hasSuffix(" second\n"))
    #expect(try String(contentsOf: url, encoding: .utf8).hasSuffix(" third\n"))
}
