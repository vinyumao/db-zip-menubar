import Darwin
import Foundation

enum PendingFileError: LocalizedError {
    case invalidSource
    case changed

    var errorDescription: String? {
        switch self {
        case .invalidSource: return "只支持普通 ZIP 文件，不能操作文件夹或符号链接。"
        case .changed: return "待处理记录或原文件已变化，未删除文件。请重新核对后再操作。"
        }
    }
}

public struct PendingFileDeletion {
    public let job: PendingJob
    fileprivate let fileNumber: UInt64?
    public var sourceMissing: Bool { fileNumber == nil }
}

@MainActor
public protocol JobQueueDelegate: AnyObject {
    func jobQueueDidUpdatePendingCount(_ count: Int)
}

/// 串行队列：稍后项不自动弹出；用户从菜单/通知打开。
@MainActor
public final class JobQueue {
    public weak var delegate: JobQueueDelegate?

    private let pendingStore: PendingStore
    private let ignoreStore: IgnoreStore
    private var activeJobID: String?

    public init(pendingStore: PendingStore, ignoreStore: IgnoreStore) {
        self.pendingStore = pendingStore
        self.ignoreStore = ignoreStore
    }

    public var pendingCount: Int { pendingStore.count() }
    public var pendingJobs: [PendingJob] { pendingStore.all() }
    public var isBusy: Bool { activeJobID != nil }
    public var activeJobIDValue: String? { activeJobID }

    /// 监听命中入队；不自动弹窗。已在队列则返回 nil。
    @discardableResult
    public func ingestDetected(url: URL, force: Bool = false) throws -> PendingJob? {
        if !force && !ZipMatcher.isTargetZip(url.lastPathComponent) {
            return nil
        }
        let job: PendingJob
        do {
            job = try PendingJob(sourceURL: url, forced: force)
        } catch CocoaError.fileReadNoSuchFile {
            // 监听事件到达主线程前，文件可能已被删除或解压。
            return nil
        }
        if ignoreStore.isIgnored(job.identity) { return nil }
        if let existing = pendingStore.all().first(where: { $0.identity.path == job.identity.path }),
           existing.matchesSource(job) || existing.id == activeJobID { return nil }
        pendingStore.upsert(job)
        notifyCount()
        return job
    }

    /// 手动选择：已存在则返回已有项。
    public func ingestManual(url: URL, force: Bool) throws -> PendingJob {
        let job = try PendingJob(sourceURL: url, forced: force)
        if let existing = pendingStore.all().first(where: { $0.identity.path == job.identity.path }),
           existing.matchesSource(job) || existing.id == activeJobID {
            if force && !existing.forced {
                var updated = existing
                updated.forced = true
                pendingStore.upsert(updated)
                notifyCount()
                return updated
            }
            return existing
        }
        pendingStore.upsert(job)
        notifyCount()
        return job
    }

    public func begin(_ job: PendingJob) {
        activeJobID = job.id
    }

    public func markLater(_ job: PendingJob) {
        pendingStore.upsert(job)
        activeJobID = nil
        notifyCount()
    }

    public func markIgnored(_ job: PendingJob) {
        ignoreStore.ignore(job.identity)
        pendingStore.remove(id: job.id)
        activeJobID = nil
        notifyCount()
    }

    public func markFinished(_ job: PendingJob) {
        pendingStore.remove(id: job.id)
        if activeJobID == job.id {
            activeJobID = nil
        }
        notifyCount()
    }

    /// 打开确认框时记录文件编号，兼容没有编号的旧记录。
    public func prepareDeletion(_ job: PendingJob) throws -> PendingFileDeletion {
        guard pendingStore.all().contains(job) else { throw PendingFileError.changed }
        let url = job.fileURL
        guard url.lastPathComponent == job.fileName, url.pathExtension.lowercased() == "zip" else {
            throw PendingFileError.invalidSource
        }
        do {
            let current = try PendingJob(sourceURL: url, forced: job.forced)
            guard job.matchesSource(current), let number = current.sourceFileNumber else {
                throw PendingFileError.changed
            }
            return PendingFileDeletion(job: job, fileNumber: number)
        } catch CocoaError.fileReadNoSuchFile {
            return PendingFileDeletion(job: job, fileNumber: nil)
        }
    }

    /// 确认后再核对一次。文件已不存在时只清理记录，其他失败保留记录。
    public func deletePendingFile(_ deletion: PendingFileDeletion) throws {
        let current = try prepareDeletion(deletion.job)
        if let number = current.fileNumber {
            guard number == deletion.fileNumber else { throw PendingFileError.changed }
            // unlink 只删除指定文件，即使路径被替换为目录也不会递归删除。
            if unlink(deletion.job.identity.path) != 0 {
                let code = errno
                if code != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            }
        }
        removeRecord(id: deletion.job.id)
    }

    public func removeRecord(id: String) {
        pendingStore.remove(id: id)
        if activeJobID == id {
            activeJobID = nil
        }
        notifyCount()
    }

    public func clearRecords(exceptIDs: Set<String> = []) {
        for job in pendingStore.all() where !exceptIDs.contains(job.id) {
            pendingStore.remove(id: job.id)
        }
        if let activeJobID, !exceptIDs.contains(activeJobID) {
            self.activeJobID = nil
        }
        notifyCount()
    }

    public func cancelActiveWithoutRemovingPending() {
        activeJobID = nil
    }

    private func notifyCount() {
        delegate?.jobQueueDidUpdatePendingCount(pendingStore.count())
    }
}
