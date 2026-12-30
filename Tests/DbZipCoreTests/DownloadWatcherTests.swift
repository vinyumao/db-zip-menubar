import XCTest
@testable import DbZipCore

private final class WatchProbe: DownloadWatcherDelegate {
    var handler: ((URL) -> Void)?
    func downloadWatcher(didDetectStableZip url: URL) { handler?(url) }
}

final class DownloadWatcherTests: XCTestCase {
    @MainActor
    func testRecreatedPathAndRestartAreDetected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("biz_123456789_1730000000000.zip")
        let watcher = DownloadWatcher(stabilitySeconds: 0.1)
        let probe = WatchProbe()
        watcher.delegate = probe
        watcher.start(directory: root, confirmedAccess: true)
        XCTAssertTrue(watcher.isWatching())
        defer { watcher.stop() }
        for iteration in 0..<3 {
            let detected = expectation(description: "detection \(iteration)")
            detected.assertForOverFulfill = true
            probe.handler = { _ in detected.fulfill() }
            try Data(String(repeating: "x", count: iteration + 1).utf8).write(to: file)
            await fulfillment(of: [detected], timeout: 5)
            probe.handler = nil
            try FileManager.default.removeItem(at: file)
            try await Task.sleep(for: .milliseconds(200))
            if iteration == 1 {
                watcher.start(directory: root, confirmedAccess: true)
                XCTAssertTrue(watcher.isWatching())
            }
        }
    }

    @MainActor
    func testKDSZipFromWatchDirectoryReachesPendingQueue() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = JobQueue(pendingStore: PendingStore(appSupportDirectory: root),
                             ignoreStore: IgnoreStore(appSupportDirectory: root))
        let file = root.appendingPathComponent("kds_diagnostics.zip")
        let watcher = DownloadWatcher(stabilitySeconds: 0.1)
        let probe = WatchProbe()
        let detected = expectation(description: "KDS ZIP queued")
        probe.handler = { url in
            XCTAssertEqual(url.lastPathComponent, file.lastPathComponent)
            XCTAssertNotNil(try? queue.ingestDetected(url: url))
            detected.fulfill()
        }
        watcher.delegate = probe
        watcher.start(directory: root, confirmedAccess: true)
        XCTAssertTrue(watcher.isWatching())
        defer { watcher.stop() }

        try Data("KDS ZIP".utf8).write(to: file)
        await fulfillment(of: [detected], timeout: 5)
        XCTAssertEqual(queue.pendingJobs.map(\.fileName), [file.lastPathComponent])
    }

    @MainActor
    func testNumberedDownloadsReachQueueAsSeparateFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = JobQueue(pendingStore: PendingStore(appSupportDirectory: root),
                             ignoreStore: IgnoreStore(appSupportDirectory: root))
        let base = "upload_log_xx_yy_TESTDEVICE001_1730000000000"
        let names = ["\(base).zip", "\(base) (1).zip", "\(base) (12).zip"]
        let watcher = DownloadWatcher(stabilitySeconds: 0.1)
        let probe = WatchProbe()
        let detected = expectation(description: "Original and numbered ZIPs queued")
        detected.expectedFulfillmentCount = names.count
        probe.handler = { url in
            XCTAssertNotNil(try? queue.ingestDetected(url: url), url.lastPathComponent)
            detected.fulfill()
        }
        watcher.delegate = probe
        watcher.start(directory: root, confirmedAccess: true)
        XCTAssertTrue(watcher.isWatching())
        defer { watcher.stop() }

        for name in names {
            try Data("same content".utf8).write(to: root.appendingPathComponent(name))
        }
        await fulfillment(of: [detected], timeout: 5)
        XCTAssertEqual(Set(queue.pendingJobs.map(\.fileName)), Set(names))
        XCTAssertEqual(Set(queue.pendingJobs.map(\.identity.path)), Set(names.map {
            FileIdentity.normalizePath(root.appendingPathComponent($0).path)
        }))
    }

    @MainActor
    func testColdStartDoesNotEnqueueExistingFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("existing".utf8).write(to: root.appendingPathComponent("existing.zip"))
        let ignored = expectation(description: "existing file must remain ignored")
        ignored.isInverted = true
        let watcher = DownloadWatcher(stabilitySeconds: 0.1)
        let probe = WatchProbe()
        probe.handler = { _ in ignored.fulfill() }
        watcher.delegate = probe
        watcher.start(directory: root, confirmedAccess: true)
        XCTAssertTrue(watcher.isWatching())
        await fulfillment(of: [ignored], timeout: 1.5)
        watcher.stop()
    }
}
