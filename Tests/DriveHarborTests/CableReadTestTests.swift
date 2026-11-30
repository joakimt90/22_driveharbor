import Foundation
import XCTest
@testable import DriveHarbor

final class CableReadTestTests: XCTestCase {
    func testReadOnlyTrialsAndUnsafePaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sample.bin")
        let contents = Data(repeating: 0xA5, count: 2 * 1024 * 1024)
        try contents.write(to: file)
        let result = try CableReadTest.run(file: file, mount: root, bytesPerRound: 1024 * 1024)
        XCTAssertEqual(result.megabytesPerSecond.count, 3)
        XCTAssertTrue(result.megabytesPerSecond.allSatisfy { $0 > 0 })
        XCTAssertEqual(try Data(contentsOf: file), contents)
        XCTAssertThrowsError(try CableReadTest.run(file: file, mount: root, bytesPerRound: 3 * 1024 * 1024))
        let link = root.appendingPathComponent("link.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try CableReadTest.run(file: link, mount: root, bytesPerRound: 1024))
        XCTAssertThrowsError(try CableReadTest.run(file: file, mount: root, bytesPerRound: 1024, shouldStop: { true }))
        XCTAssertThrowsError(try CableReadTest.run(file: file, mount: root, bytesPerRound: 1024,
            progress: { round, _ in
                if round == 1 { try? Data(repeating: 0, count: contents.count).write(to: file) }
            }))
    }
}
