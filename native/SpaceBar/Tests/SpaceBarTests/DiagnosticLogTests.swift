import XCTest
@testable import SpaceBar

final class DiagnosticLogTests: XCTestCase {
    private func directory() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: path) }
        return path
    }
    func testEventHasSortableTimeAndIdentifiers() throws {
        let path = try directory()
        DiagnosticLog.record("space_destroyed", fields: ["space": 670], directory: path)
        let data = try Data(contentsOf: path.appendingPathComponent("events.jsonl"))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(value["event"] as? String, "space_destroyed")
        XCTAssertEqual(value["space"] as? Int, 670)
        XCTAssertNotNil(value["time"])
        XCTAssertNotNil(value["uptime"])
        XCTAssertNotNil(value["pid"])
    }
    func testConcurrentEventsRemainSeparateValidJSONLines() throws {
        let path = try directory()
        DispatchQueue.concurrentPerform(iterations: 32) { index in
            DiagnosticLog.record("window_moved", fields: ["index": index], directory: path)
        }
        let lines = try String(contentsOf: path.appendingPathComponent("events.jsonl")).split(separator: "\n")
        XCTAssertEqual(lines.count, 32)
        for line in lines { XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(line.utf8))) }
    }
    func testRotationKeepsNewEventsInABoundedFile() throws {
        let path = try directory()
        try Data(repeating: 0x78, count: 4 * 1024 * 1024).write(to: path.appendingPathComponent("events.jsonl"))
        DiagnosticLog.record("bar_started", directory: path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path.appendingPathComponent("events.jsonl.1").path))
        let value = try Data(contentsOf: path.appendingPathComponent("events.jsonl"))
        XCTAssertLessThan(value.count, 1024)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: value))
    }
}
