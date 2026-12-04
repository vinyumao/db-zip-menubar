import XCTest
@testable import DbZipCore

final class ReliabilityTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dbzip-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func zip(_ name: String, file: String, text: String) throws -> URL {
        let input = root.appendingPathComponent(UUID().uuidString)
        let source = input.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: source, atomically: true, encoding: .utf8)
        let archive = root.appendingPathComponent(name)
        let result = try FoundationProcessRunner().run(executable: URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-c", "-k", input.path, archive.path])
        XCTAssertEqual(result.exitCode, 0)
        return archive
    }

    func testUnpackFailureKeepsSourceAndRetrySucceeds() throws {
        let archive = try zip("data.zip", file: "a.db", text: "data")
        let runner = FailOnceRunner()
        let service = UnpackService(processRunner: runner)
        let output = root.appendingPathComponent("output")
        XCTAssertThrowsError(try service.unpack(zipURL: archive, dbRoot: output))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        let result = try service.unpack(zipURL: archive, dbRoot: output)
        XCTAssertEqual(try String(contentsOf: result.extractDirectory.appendingPathComponent("a.db")), "data")
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
    }

    func testSameNameArchivesNeverMerge() throws {
        let output = root.appendingPathComponent("output")
        let first = try UnpackService().unpack(zipURL: zip("data.zip", file: "old.db", text: "old"), dbRoot: output)
        let second = try UnpackService().unpack(zipURL: zip("data.zip", file: "new.db", text: "new"), dbRoot: output)
        XCTAssertNotEqual(first.extractDirectory, second.extractDirectory)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: second.extractDirectory.path), ["new.db"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.extractDirectory.appendingPathComponent("old.db").path))
    }

    func testCorruptArchivePreservedAndNoPublishedDirectory() throws {
        let archive = root.appendingPathComponent("broken.zip")
        try Data("broken".utf8).write(to: archive)
        let output = root.appendingPathComponent("output")
        XCTAssertThrowsError(try UnpackService().unpack(zipURL: archive, dbRoot: output))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        let day = output.appendingPathComponent(UnpackService.dayFolderName(date: Date()))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: day.path).isEmpty)
    }

    func testProcessDrainsLargeStdoutAndStderr() throws {
        let result = try FoundationProcessRunner(timeout: 10, outputLimit: 4 * 1024 * 1024).run(
            executable: URL(fileURLWithPath: "/usr/bin/awk"),
            arguments: ["BEGIN { for(i=0;i<100000;i++) { print \"abcdefghijklmnop\"; print \"qrstuvwxyz012345\" > \"/dev/stderr\" } }"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout.utf8.count, 1_700_000)
        XCTAssertEqual(result.stderr.utf8.count, 1_700_000)
    }

    func testProcessTimeoutAndCancellation() throws {
        let start = Date()
        XCTAssertThrowsError(try FoundationProcessRunner(timeout: 0.1).run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["20"])) {
            guard case OperationError.timedOut = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        let control = OperationControl()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { control.cancel() }
        XCTAssertThrowsError(try FoundationProcessRunner(control: control).run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["20"])) {
            guard case OperationError.cancelled = $0 else { return XCTFail("\($0)") }
        }
    }

    func testCancelledCopyLeavesNoPartialNumberedFolder() throws {
        let file = root.appendingPathComponent("a.db")
        try Data("db".utf8).write(to: file)
        let output = root.appendingPathComponent("output")
        let control = OperationControl()
        control.cancel()
        XCTAssertThrowsError(try LocalCopyService().copyFiles([file], to: output, control: control))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
    }

    func testCopyRejectsRecursiveDestinationAndSymlinks() throws {
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        XCTAssertThrowsError(try LocalCopyService().copyFiles([source], to: source.appendingPathComponent("nested")))
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try FileManifest.entries(at: link))
    }

    @MainActor
    func testPreviewRequiresConfirmationAndRecordsOutcome() async throws {
        let archiveName = "biz_123456789_1730000000000"
        let archive = try zip("\(archiveName).ZIP", file: "a.db", text: "db")
        let output = root.appendingPathComponent("destination")
        let extracts = ExtractHistoryStore(appSupportDirectory: root)
        let history = HistoryStore(appSupportDirectory: root, legacyHistoryURL: root.appendingPathComponent("none"))
        let settings = AppSettings(dbRootDirectory: root.appendingPathComponent("unpacked").path)
        let date = Date()
        let oldExtract = settings.dbRootDirectoryURL.appendingPathComponent(UnpackService.dayFolderName(date: date))
            .appendingPathComponent(archiveName)
        try FileManager.default.createDirectory(at: oldExtract, withIntermediateDirectories: true)
        let coordinator = WizardCoordinator(job: PendingJob(identity: try FileIdentity(url: archive), fileName: archive.lastPathComponent),
            settings: settings, unpackService: UnpackService(dateProvider: { date }), history: history,
            extractHistory: extracts, makeAdb: { AdbClient() })
        await coordinator.startUnpack()
        XCTAssertEqual(coordinator.step, .chooseDestination)
        XCTAssertEqual(coordinator.extractDirectory?.lastPathComponent, "\(archiveName)_1")
        coordinator.chooseDestination(.path)
        coordinator.selectPath(output.path, typed: true)
        await coordinator.chooseContentMode(.common)
        XCTAssertEqual(coordinator.step, .preview)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        await coordinator.confirmPreview()
        XCTAssertEqual(coordinator.step, .success)
        let imported = output.appendingPathComponent("01").appendingPathComponent(archiveName)
        XCTAssertEqual(try String(contentsOf: imported.appendingPathComponent("a.db")), "db")
        XCTAssertEqual(coordinator.success?.pathDescription, imported.path)
        XCTAssertEqual(extracts.list().first?.status, "成功")
        XCTAssertEqual(extracts.list().first?.destination, imported.path)
        XCTAssertEqual(history.lastSuccessfulAction()?.path, output.path)
    }

    @MainActor
    func testKDSUsesOnlyItsOwnLastPathAndKeepsNestedFiles() async throws {
        let archiveName = "kds_in-ID_123456789_testdevice_1730000000000"
        let name = "\(archiveName).zip"
        let archive = try zip(name, file: "logs/log-1.log", text: "diagnostic log")
        let output = root.appendingPathComponent("kds-output")
        let posOutput = root.appendingPathComponent("pos-output")
        try FileManager.default.createDirectory(at: posOutput, withIntermediateDirectories: true)
        let settings = AppSettings(dbRootDirectory: root.appendingPathComponent("unpacked").path)
        let extracts = ExtractHistoryStore(appSupportDirectory: root)
        let posHistory = HistoryStore(appSupportDirectory: root, legacyHistoryURL: root.appendingPathComponent("none"))
        let posAction = LastSuccessfulAction(kind: .path, contentMode: .common, path: posOutput.path, ts: 0)
        posHistory.touchPath(posOutput.path)
        posHistory.saveLastSuccessfulAction(posAction)
        let kdsHistory = HistoryStore(appSupportDirectory: root, archiveKind: .kds,
                                      legacyHistoryURL: root.appendingPathComponent("history.json"))
        let makeAdb = {
            XCTFail("KDS workflow must not access ADB")
            return AdbClient()
        }
        let coordinator = WizardCoordinator(job: PendingJob(identity: try FileIdentity(url: archive), fileName: name),
                                            settings: settings, history: kdsHistory, extractHistory: extracts, makeAdb: makeAdb)
        await coordinator.refreshLastActionAvailability()
        XCTAssertEqual(coordinator.lastActionAvailability, .none)
        XCTAssertTrue(coordinator.pathHistory.isEmpty)
        let posPreset = ProcessingPreset(name: "POS", kind: .path, mode: .common, path: posOutput.path, device: nil)
        await coordinator.startPreset(posPreset)
        XCTAssertEqual(coordinator.step, .confirm)
        XCTAssertNotNil(coordinator.lastActionBlockReason)

        await coordinator.startUnpack()
        XCTAssertEqual(coordinator.step, .choosePath)
        coordinator.chooseDestination(.device)
        coordinator.chooseDestination(.both)
        XCTAssertEqual(coordinator.destinationKind, .path)
        coordinator.selectPath(output.path, typed: true)
        await coordinator.chooseContentMode(.common)
        XCTAssertEqual(coordinator.step, .preview)
        XCTAssertEqual(coordinator.contentMode, .tree)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        await coordinator.confirmPreview()
        XCTAssertEqual(coordinator.step, .success)
        let firstImport = output.appendingPathComponent("01").appendingPathComponent(archiveName)
        XCTAssertEqual(try String(contentsOf: firstImport.appendingPathComponent("logs/log-1.log")), "diagnostic log")
        XCTAssertEqual(coordinator.success?.pathDescription, firstImport.path)
        XCTAssertEqual(posHistory.lastSuccessfulAction(), posAction)

        let reopenedHistory = HistoryStore(appSupportDirectory: root, archiveKind: .kds)
        XCTAssertEqual(reopenedHistory.lastSuccessfulAction()?.path, output.path)
        XCTAssertEqual(reopenedHistory.listPaths().map(\.path), [output.path])
        let extracted = try XCTUnwrap(coordinator.extractDirectory)
        try Data("metadata".utf8).write(to: extracted.appendingPathComponent(".DS_Store"))
        let resumed = WizardCoordinator.resumeFromExtract(extractDirectory: extracted, sourceFileName: name, settings: settings,
                                                          history: reopenedHistory, extractHistory: extracts, makeAdb: makeAdb)
        XCTAssertEqual(resumed.step, .contentMode)
        XCTAssertEqual(resumed.selectedPath, output.path)
        await resumed.chooseContentMode(.tree)
        await resumed.confirmPreview()
        XCTAssertEqual(resumed.step, .success)
        let secondImport = output.appendingPathComponent("02").appendingPathComponent(archiveName)
        XCTAssertEqual(try String(contentsOf: secondImport.appendingPathComponent("logs/log-1.log")), "diagnostic log")
        XCTAssertEqual(try String(contentsOf: secondImport.appendingPathComponent(".DS_Store")), "metadata")
        XCTAssertEqual(resumed.success?.pathDescription, secondImport.path)

        try FileManager.default.removeItem(at: output)
        let missing = WizardCoordinator.resumeFromExtract(extractDirectory: extracted, sourceFileName: name, settings: settings,
                                                          history: reopenedHistory, extractHistory: extracts, makeAdb: makeAdb)
        XCTAssertEqual(missing.step, .choosePath)
        XCTAssertNil(missing.selectedPath)
        XCTAssertTrue(missing.pathHistory.isEmpty)
    }
}

private final class FailOnceRunner: ProcessRunning {
    var failed = false
    func run(executable: URL, arguments: [String]) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        if arguments.first == "-x", !failed { failed = true; return (1, "", "simulated failure") }
        return try FoundationProcessRunner().run(executable: executable, arguments: arguments)
    }
}
