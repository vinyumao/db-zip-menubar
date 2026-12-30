import XCTest
@testable import DbZipCore

final class JobQueueTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("biz_123456789_1730000000000.zip") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @MainActor
    private func makeQueue() -> JobQueue {
        JobQueue(pendingStore: PendingStore(appSupportDirectory: root),
                 ignoreStore: IgnoreStore(appSupportDirectory: root))
    }

    @MainActor
    func testReplacementRefreshesPendingIdentityButNeverReplacesActiveJob() throws {
        let queue = makeQueue()
        try Data("one".utf8).write(to: file)
        let first = try XCTUnwrap(queue.ingestDetected(url: file))
        XCTAssertNil(try queue.ingestDetected(url: file))
        try Data("replacement".utf8).write(to: file)
        let replacement = try XCTUnwrap(queue.ingestDetected(url: file))
        XCTAssertNotEqual(replacement.id, first.id)
        XCTAssertEqual(queue.pendingCount, 1)
        XCTAssertEqual(replacement.identity, try FileIdentity(url: file))
        queue.begin(replacement)
        try Data("newer replacement".utf8).write(to: file)
        XCTAssertNil(try queue.ingestDetected(url: file))
        XCTAssertEqual(queue.pendingJobs.first?.id, replacement.id)
        XCTAssertEqual(PendingStore(appSupportDirectory: root).all().first?.id, replacement.id)
    }

    @MainActor
    func testDeleteOnlySelectedCopyAndClearRecordsKeepsOriginal() throws {
        let queue = makeQueue()
        let copy = root.appendingPathComponent("biz_123456789_1730000000000 (1).zip")
        try Data("zip".utf8).write(to: file)
        try FileManager.default.copyItem(at: file, to: copy)
        let original = try XCTUnwrap(queue.ingestDetected(url: file))
        let duplicate = try XCTUnwrap(queue.ingestDetected(url: copy))

        let restored = makeQueue()
        restored.begin(duplicate)
        try restored.deletePendingFile(restored.prepareDeletion(duplicate))
        XCTAssertFalse(restored.isBusy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(makeQueue().pendingJobs, [original])
        restored.clearRecords()
        XCTAssertTrue(makeQueue().pendingJobs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), Data("zip".utf8))
    }

    @MainActor
    func testStaleConfirmationCannotDeleteReplacementOrNewRecord() throws {
        let queue = makeQueue()
        try Data("old".utf8).write(to: file)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let original = try queue.ingestManual(url: file, force: false)
        let deletion = try queue.prepareDeletion(original)
        try Data("new".utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        XCTAssertEqual(original.identity, try FileIdentity(url: file))
        XCTAssertThrowsError(try queue.deletePendingFile(deletion))
        XCTAssertEqual(queue.pendingJobs, [original])
        let replacement = try XCTUnwrap(queue.ingestDetected(url: file))
        XCTAssertThrowsError(try queue.deletePendingFile(deletion))
        XCTAssertEqual(queue.pendingJobs, [replacement])
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
    }

    @MainActor
    func testChangedFileAndUnsafeTypesPreserveActiveRecord() throws {
        let queue = makeQueue()
        try Data("zip".utf8).write(to: file)
        let job = try XCTUnwrap(queue.ingestDetected(url: file))
        let deletion = try queue.prepareDeletion(job)
        queue.begin(job)
        try Data("changed".utf8).write(to: file)
        XCTAssertThrowsError(try queue.deletePendingFile(deletion))
        let target = root.appendingPathComponent("keep.zip")
        try FileManager.default.moveItem(at: file, to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertThrowsError(try queue.deletePendingFile(deletion))
        XCTAssertEqual(try Data(contentsOf: file), Data("changed".utf8))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let child = file.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: child)
        XCTAssertThrowsError(try queue.deletePendingFile(deletion))
        XCTAssertTrue(FileManager.default.fileExists(atPath: child.path))
        XCTAssertEqual(queue.activeJobIDValue, job.id)
        XCTAssertEqual(makeQueue().pendingJobs, [job])
    }

    @MainActor
    func testLegacyConfirmationProtectsIdenticalReplacementAndReappearingFile() throws {
        try Data("zip".utf8).write(to: file)
        let legacy = PendingJob(identity: try FileIdentity(url: file), fileName: file.lastPathComponent)
        PendingStore(appSupportDirectory: root).upsert(legacy)
        let queue = makeQueue()
        let deletion = try queue.prepareDeletion(legacy)
        let backup = root.appendingPathComponent("backup")
        try FileManager.default.moveItem(at: file, to: backup)
        let missing = try queue.prepareDeletion(legacy)
        try FileManager.default.copyItem(at: backup, to: file)
        XCTAssertEqual(legacy.identity, try FileIdentity(url: file))
        XCTAssertThrowsError(try queue.deletePendingFile(deletion))
        XCTAssertThrowsError(try queue.deletePendingFile(missing))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(makeQueue().pendingJobs, [legacy])
    }

    @MainActor
    func testMissingSourceAndLegacyRecord() throws {
        try Data("zip".utf8).write(to: file)
        let legacy = PendingJob(identity: try FileIdentity(url: file), fileName: file.lastPathComponent)
        PendingStore(appSupportDirectory: root).upsert(legacy)
        let queue = makeQueue()
        try queue.deletePendingFile(queue.prepareDeletion(legacy))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try Data("again".utf8).write(to: file)
        let missing = try queue.ingestManual(url: file, force: false)
        try FileManager.default.removeItem(at: file)
        let deletion = try queue.prepareDeletion(missing)
        XCTAssertTrue(deletion.sourceMissing)
        XCTAssertNil(try queue.ingestDetected(url: file))
        try queue.deletePendingFile(deletion)
        XCTAssertTrue(makeQueue().pendingJobs.isEmpty)
    }
}
