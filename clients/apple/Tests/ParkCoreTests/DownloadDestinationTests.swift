import Foundation
import XCTest
@testable import ParkCore

final class DownloadDestinationTests: XCTestCase {
    func testExistingDirectoryAndMissingChild() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try ProgressSession.checkDownloadDestination(root)
        try ProgressSession.checkDownloadDestination(root.appendingPathComponent("future", isDirectory: true))
    }

    func testRegularFileAndChildOfFileRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file")
        try Data([0]).write(to: file)
        XCTAssertThrowsError(try ProgressSession.checkDownloadDestination(file))
        XCTAssertThrowsError(try ProgressSession.checkDownloadDestination(file.appendingPathComponent("child")))
    }
}
