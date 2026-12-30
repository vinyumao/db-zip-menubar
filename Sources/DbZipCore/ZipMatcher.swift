import Foundation

public enum ZipArchiveKind: String, Codable, Sendable {
    case pos
    case kds
}

/// 支持 KDS 诊断包、POS 业务包和 upload_log 日志包。
public enum ZipMatcher {
    // 浏览器重复下载时会在扩展名前追加「 (1)」等序号，入队时仍使用原文件名。
    private static let timestampSuffix = #"_[0-9]{10,}(?: ?\([1-9][0-9]*\))?\.zip$"#
    private static let uploadLogPattern = #"^upload_log_[^_]+_[^_]+_[^_]+"# + timestampSuffix

    public static func archiveKind(for fileName: String) -> ZipArchiveKind {
        let lower = fileName.lowercased()
        return lower.hasPrefix("kds_") && lower.hasSuffix(".zip") ? .kds : .pos
    }

    public static func isTargetZip(_ fileName: String) -> Bool {
        let lower = fileName.lowercased()
        guard lower.hasSuffix(".zip") else { return false }
        if archiveKind(for: fileName) == .kds { return true }

        if lower.range(of: uploadLogPattern, options: .regularExpression) != nil {
            return true
        }

        let underscoreCount = fileName.filter { $0 == "_" }.count
        guard underscoreCount >= 2 else { return false }

        guard fileName.range(of: #"(^|_)[0-9]{9}_"#, options: .regularExpression) != nil else {
            return false
        }

        guard lower.range(of: timestampSuffix, options: .regularExpression) != nil else {
            return false
        }

        return true
    }

    public static func mismatchReason(for fileName: String) -> String? {
        if isTargetZip(fileName) { return nil }

        let lower = fileName.lowercased()
        if !lower.hasSuffix(".zip") {
            return "文件名不以 .zip 结尾"
        }
        if lower.hasPrefix("upload_log_") {
            return "日志文件名应为 upload_log_<字段1>_<字段2>_<设备号>_<时间戳（至少 10 位数字）>.zip"
        }
        if fileName.filter({ $0 == "_" }).count < 2 {
            return "下划线数量不足 2 个"
        }
        if fileName.range(of: #"(^|_)[0-9]{9}_"#, options: .regularExpression) == nil {
            return "缺少 9 位数字段（业务号）"
        }
        if lower.range(of: timestampSuffix, options: .regularExpression) == nil {
            return "缺少末尾时间戳段"
        }
        return "不符合目标 zip 规则"
    }
}
