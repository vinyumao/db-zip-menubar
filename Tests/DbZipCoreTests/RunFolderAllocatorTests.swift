import XCTest
@testable import DbZipCore

final class RunFolderAllocatorTests: XCTestCase {
    func testStartsFrom01WhenEmpty() {
        let name = RunFolderAllocator.nextFolderName(existingNames: []) { _ in false }
        XCTAssertEqual(name, "01")
    }

    func testReusesMaxWhenEmpty() {
        let name = RunFolderAllocator.nextFolderName(existingNames: ["01", "02", "notes"]) { folder in
            folder == "02"
        }
        XCTAssertEqual(name, "02")
    }

    func testIncrementsWhenMaxNotEmpty() {
        let name = RunFolderAllocator.nextFolderName(existingNames: ["01", "02", "03"]) { _ in false }
        XCTAssertEqual(name, "04")
    }

    func testIgnoresNonNumericNames() {
        let name = RunFolderAllocator.nextFolderName(existingNames: ["abc", "v2", "09"]) { _ in false }
        XCTAssertEqual(name, "10")
    }

    func testLocalCopyAllocatesNumberedFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let fileA = srcDir.appendingPathComponent("a.txt")
        try "a".write(to: fileA, atomically: true, encoding: .utf8)

        let destBase = root.appendingPathComponent("dest", isDirectory: true)
        let service = LocalCopyService()

        let first = try service.copyCommonFiles([fileA], to: destBase)
        XCTAssertEqual(first.lastPathComponent, "01")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.appendingPathComponent("a.txt").path))

        let second = try service.copyCommonFiles([fileA], to: destBase)
        XCTAssertEqual(second.lastPathComponent, "02")

        // 清空 02 后应复用
        try FileManager.default.removeItem(at: second.appendingPathComponent("a.txt"))
        let reused = try service.copyCommonFiles([fileA], to: destBase)
        XCTAssertEqual(reused.lastPathComponent, "02")
    }

    func testArchiveFolderIsPublishedUnderTheNumberedFolder() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let logs = root.appendingPathComponent("logs", isDirectory: true)
        try fileManager.createDirectory(at: logs, withIntermediateDirectories: true)
        try "log".write(to: logs.appendingPathComponent("event.log"), atomically: true, encoding: .utf8)

        let base = root.appendingPathComponent("debug", isDirectory: true)
        let service = LocalCopyService()
        let archiveFolderName = "report.2026-12-04"
        let first = try service.copyFiles([logs], to: base, archiveFolderName: archiveFolderName)
        XCTAssertEqual(first.path, base.appendingPathComponent("01").appendingPathComponent(archiveFolderName).path)
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: first.deletingLastPathComponent().path), [archiveFolderName])
        XCTAssertEqual(try String(contentsOf: first.appendingPathComponent("logs/event.log"), encoding: .utf8), "log")

        let second = try service.copyFiles([logs], to: base, archiveFolderName: archiveFolderName)
        XCTAssertEqual(second.deletingLastPathComponent().lastPathComponent, "02")
        try fileManager.removeItem(at: second)
        let reused = try service.copyFiles([logs], to: base, archiveFolderName: archiveFolderName)
        XCTAssertEqual(reused, second)
    }

    func testArchiveFolderRejectsInvalidNamesAndCleansUpOnCancellation() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let source = root.appendingPathComponent("data.txt")
        try Data("data".utf8).write(to: source)
        let base = root.appendingPathComponent("debug", isDirectory: true)
        let service = LocalCopyService()
        for name in ["", ".", "..", "other/folder", "invalid\0name"] {
            XCTAssertThrowsError(try service.copyFiles([source], to: base, archiveFolderName: name)) { error in
                guard case CopyError.invalidSelection = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
        XCTAssertFalse(fileManager.fileExists(atPath: base.path))

        let control = OperationControl()
        control.cancel()
        XCTAssertThrowsError(try service.copyFiles([source], to: base, archiveFolderName: "report", control: control)) { error in
            guard case OperationError.cancelled = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(try fileManager.contentsOfDirectory(atPath: base.path).isEmpty)
    }
}
