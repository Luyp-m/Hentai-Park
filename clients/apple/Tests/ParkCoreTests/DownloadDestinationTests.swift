import Foundation
import XCTest
@testable import ParkCore

final class DownloadDestinationTests: XCTestCase {
    func testCapacityIsOnlyABasicCheck() throws {
        XCTAssertThrowsError(try ProgressSession.checkDownloadCapacity(0))
        XCTAssertThrowsError(try ProgressSession.checkDownloadCapacity(-1))
        try ProgressSession.checkDownloadCapacity(nil)
        try ProgressSession.checkDownloadCapacity(1)
    }

    func testReadOnlyDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? fm.removeItem(at: root)
        }
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        XCTAssertThrowsError(try ProgressSession.checkDownloadDestination(root))
    }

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
