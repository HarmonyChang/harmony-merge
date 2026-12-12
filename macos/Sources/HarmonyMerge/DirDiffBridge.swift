import Foundation
import HarmonyMergeCABI

enum DirCompareStrategyOption: UInt32, CaseIterable {
    case sizeAndMtime = 0
    case contentHash = 1
    case textIgnoreRules = 2

    var title: String {
        switch self {
        case .sizeAndMtime: return "大小 + 修改时间"
        case .contentHash: return "内容哈希 (blake3)"
        case .textIgnoreRules: return "按文本忽略规则校验"
        }
    }
}

enum DirEntryStatusKind: UInt32 {
    case equal = 0
    case different = 1
    case leftOnly = 2
    case rightOnly = 3
    case textIgnoredEqual = 4
}

enum DirSyncModeOption: UInt32, CaseIterable {
    case leftToRightIncremental = 0
    case leftToRightMirror = 1
    case rightToLeftIncremental = 2
    case rightToLeftMirror = 3

    var title: String {
        switch self {
        case .leftToRightIncremental: return "左 → 右（增量，不含删除）"
        case .leftToRightMirror: return "左 → 右（镜像，含删除）"
        case .rightToLeftIncremental: return "右 → 左（增量，不含删除）"
        case .rightToLeftMirror: return "右 → 左（镜像，含删除）"
        }
    }

    var shortLabel: String {
        switch self {
        case .leftToRightIncremental: return "左 → 右增量"
        case .leftToRightMirror: return "左 → 右镜像"
        case .rightToLeftIncremental: return "右 → 左增量"
        case .rightToLeftMirror: return "右 → 左镜像"
        }
    }
}

enum SyncOpKindOption: UInt32 {
    case create = 1
    case overwrite = 2
    case delete = 3
}

struct DirCompareConfig {
    var strategy: DirCompareStrategyOption = .sizeAndMtime
    var recursive: Bool = true
    var respectGitignore: Bool = true
    var excludeGlobs: [String] = ["node_modules", "target", ".git", ".idea", "__pycache__", ".DS_Store"]
    var ignoreWhitespaceForTextCheck: Bool = false
}

struct DirFileEntry {
    let relPath: String
    let leftAbsPath: String?
    let rightAbsPath: String?
    let status: DirEntryStatusKind
    let hasLeft: Bool
    let hasRight: Bool
    let isSymlink: Bool
    let caseMismatch: Bool
    let leftSize: UInt64
    let leftMtimeSecs: UInt64
    let rightSize: UInt64
    let rightMtimeSecs: UInt64
}

struct DryRunActionItem {
    let kind: SyncOpKindOption
    let isSymlink: Bool
    let relPath: String
    let sourcePath: String
    let targetPath: String
    let sizeBytes: UInt64
}

struct DryRunPlanInfo {
    let mode: DirSyncModeOption
    let createCount: Int
    let overwriteCount: Int
    let deleteCount: Int
    let actions: [DryRunActionItem]
}

struct SyncExecutionReport {
    var createdCount: Int = 0
    var overwrittenCount: Int = 0
    var deletedCount: Int = 0
    var skippedCount: Int = 0
    var failures: [(relPath: String, error: String)] = []
}

/// Tree node powering `NSOutlineView` with automatic collapsed-folder diff rollups (SPEC 2.3).
final class DirTreeNode {
    let name: String
    let relPath: String
    let isDirectory: Bool
    var fileEntry: DirFileEntry?
    var children: [DirTreeNode] = []

    // Rollup counts for directory nodes
    var diffCount: Int = 0
    var leftOnlyCount: Int = 0
    var rightOnlyCount: Int = 0
    var equalCount: Int = 0

    init(name: String, relPath: String, isDirectory: Bool, fileEntry: DirFileEntry? = nil) {
        self.name = name
        self.relPath = relPath
        self.isDirectory = isDirectory
        self.fileEntry = fileEntry
    }

    var totalNonEqualCount: Int {
        diffCount + leftOnlyCount + rightOnlyCount
    }

    func collectAllFileRelPaths(into out: inout [String]) {
        if !isDirectory {
            out.append(relPath)
        } else {
            for child in children {
                child.collectAllFileRelPaths(into: &out)
            }
        }
    }
}

/// Swift wrapper around Rust `HmDirDiffHandle` + tree projection + safe step-by-step sync executor.
final class RustDirDiffSession {
    private var handle: OpaquePointer?
    private(set) var leftRoot: String
    private(set) var rightRoot: String
    private(set) var config: DirCompareConfig
    private(set) var summary: HmDirSummary = HmDirSummary(
        total_files: 0, different_count: 0, left_only_count: 0,
        right_only_count: 0, equal_count: 0, ignored_text_equal_count: 0
    )
    private(set) var entries: [DirFileEntry] = []

    init?(leftRoot: String, rightRoot: String, config: DirCompareConfig = DirCompareConfig()) {
        self.leftRoot = leftRoot
        self.rightRoot = rightRoot
        self.config = config
        guard reload(config: config) else { return nil }
    }

    deinit {
        if let h = handle {
            hm_dir_diff_free(h)
        }
    }

    @discardableResult
    func reload(leftRoot: String? = nil, rightRoot: String? = nil, config: DirCompareConfig? = nil) -> Bool {
        if let l = leftRoot { self.leftRoot = l }
        if let r = rightRoot { self.rightRoot = r }
        if let c = config { self.config = c }

        if let old = handle {
            hm_dir_diff_free(old)
            handle = nil
        }

        let globsText = self.config.excludeGlobs.joined(separator: "\n")
        let newHandle = self.leftRoot.withCString { lp in
            self.rightRoot.withCString { rp in
                globsText.withCString { gp in
                    hm_dir_compare(
                        lp,
                        rp,
                        self.config.strategy.rawValue,
                        self.config.recursive ? 1 : 0,
                        self.config.respectGitignore ? 1 : 0,
                        gp,
                        self.config.ignoreWhitespaceForTextCheck ? 1 : 0
                    )
                }
            }
        }
        guard let valid = newHandle else { return false }
        self.handle = valid
        self.summary = hm_dir_diff_summary(valid)
        loadEntries(valid)
        return true
    }

    private func loadEntries(_ h: OpaquePointer) {
        let batch = hm_dir_diff_export_entries(h)
        defer { hm_dir_entry_batch_free(batch) }

        entries.removeAll(keepingCapacity: true)
        guard let ptr = batch.entries, batch.entry_count > 0 else { return }
        let base = batch.text_bytes
        entries.reserveCapacity(Int(batch.entry_count))

        for i in 0..<Int(batch.entry_count) {
            let m = ptr[i]
            let rel = decodeSlice(base: base, offset: Int(m.rel_path_offset), len: Int(m.rel_path_len))
            let leftP = m.left_path_len > 0 ? decodeSlice(base: base, offset: Int(m.left_path_offset), len: Int(m.left_path_len)) : nil
            let rightP = m.right_path_len > 0 ? decodeSlice(base: base, offset: Int(m.right_path_offset), len: Int(m.right_path_len)) : nil
            entries.append(
                DirFileEntry(
                    relPath: rel,
                    leftAbsPath: leftP,
                    rightAbsPath: rightP,
                    status: DirEntryStatusKind(rawValue: m.status) ?? .different,
                    hasLeft: (m.flags & 1) != 0,
                    hasRight: (m.flags & 2) != 0,
                    isSymlink: (m.flags & 4) != 0,
                    caseMismatch: (m.flags & 8) != 0,
                    leftSize: m.left_size,
                    leftMtimeSecs: m.left_mtime_secs,
                    rightSize: m.right_size,
                    rightMtimeSecs: m.right_mtime_secs
                )
            )
        }
    }

    /// Build filtered hierarchical tree with directory rollup badges.
    func buildTree(statusFilter: DirEntryStatusKind?, searchQuery: String) -> [DirTreeNode] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let root = DirTreeNode(name: "", relPath: "", isDirectory: true)

        for entry in entries {
            if let f = statusFilter {
                switch f {
                case .different:
                    if entry.status != .different && entry.status != .textIgnoredEqual { continue }
                default:
                    if entry.status != f { continue }
                }
            }
            if !query.isEmpty && !entry.relPath.lowercased().contains(query) {
                continue
            }

            let parts = entry.relPath.split(separator: "/").map(String.init)
            var current = root
            var builtPath = ""
            for (idx, part) in parts.enumerated() {
                builtPath = builtPath.isEmpty ? part : "\(builtPath)/\(part)"
                let isLast = (idx == parts.count - 1)
                if isLast {
                    let leaf = DirTreeNode(name: part, relPath: entry.relPath, isDirectory: false, fileEntry: entry)
                    current.children.append(leaf)
                } else {
                    if let existing = current.children.first(where: { $0.isDirectory && $0.name == part }) {
                        current = existing
                    } else {
                        let folder = DirTreeNode(name: part, relPath: builtPath, isDirectory: true)
                        current.children.append(folder)
                        current = folder
                    }
                }
            }
        }

        func rollupAndSort(_ node: DirTreeNode) {
            for child in node.children {
                if child.isDirectory {
                    rollupAndSort(child)
                    node.diffCount += child.diffCount
                    node.leftOnlyCount += child.leftOnlyCount
                    node.rightOnlyCount += child.rightOnlyCount
                    node.equalCount += child.equalCount
                } else if let e = child.fileEntry {
                    switch e.status {
                    case .different, .textIgnoredEqual: node.diffCount += 1
                    case .leftOnly: node.leftOnlyCount += 1
                    case .rightOnly: node.rightOnlyCount += 1
                    case .equal: node.equalCount += 1
                    }
                }
            }
            node.children.sort { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }

        rollupAndSort(root)
        return root.children
    }

    func buildDryRunPlan(selectedRelPaths: Set<String>?, mode: DirSyncModeOption) -> DryRunPlanInfo {
        guard let h = handle else {
            return DryRunPlanInfo(mode: mode, createCount: 0, overwriteCount: 0, deleteCount: 0, actions: [])
        }
        let raw: HmDryRunPlan
        if let sel = selectedRelPaths {
            let joined = sel.joined(separator: "\n")
            raw = joined.withCString { ptr in
                hm_dir_build_dry_run(h, ptr, mode.rawValue)
            }
        } else {
            raw = hm_dir_build_dry_run(h, nil, mode.rawValue)
        }
        defer { hm_dir_dry_run_free(raw) }

        var actions: [DryRunActionItem] = []
        if let ptr = raw.actions, raw.action_count > 0 {
            let base = raw.text_bytes
            actions.reserveCapacity(Int(raw.action_count))
            for i in 0..<Int(raw.action_count) {
                let a = ptr[i]
                actions.append(
                    DryRunActionItem(
                        kind: SyncOpKindOption(rawValue: a.kind) ?? .create,
                        isSymlink: a.is_symlink != 0,
                        relPath: decodeSlice(base: base, offset: Int(a.rel_path_offset), len: Int(a.rel_path_len)),
                        sourcePath: decodeSlice(base: base, offset: Int(a.source_offset), len: Int(a.source_len)),
                        targetPath: decodeSlice(base: base, offset: Int(a.target_offset), len: Int(a.target_len)),
                        sizeBytes: a.size_bytes
                    )
                )
            }
        }
        return DryRunPlanInfo(
            mode: mode,
            createCount: Int(raw.create_count),
            overwriteCount: Int(raw.overwrite_count),
            deleteCount: Int(raw.delete_count),
            actions: actions
        )
    }

    /// Execute a Dry Run plan safely: single-file atomic copy via Rust, deletions via macOS Trash,
    /// backup-to-Trash before overwrite if enabled, stopping or skipping on error and returning full report.
    static func executeSyncPlan(
        _ plan: DryRunPlanInfo,
        backupOverwritesToTrash: Bool,
        stopOnFirstError: Bool = false
    ) -> SyncExecutionReport {
        var report = SyncExecutionReport()
        let fm = FileManager.default

        for action in plan.actions {
            switch action.kind {
            case .delete:
                let url = URL(fileURLWithPath: action.targetPath)
                guard fm.fileExists(atPath: action.targetPath) else {
                    report.skippedCount += 1
                    continue
                }
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                    report.deletedCount += 1
                } catch {
                    report.failures.append((action.relPath, error.localizedDescription))
                    if stopOnFirstError { return report }
                }

            case .create, .overwrite:
                if action.kind == .overwrite && backupOverwritesToTrash && fm.fileExists(atPath: action.targetPath) {
                    let srcURL = URL(fileURLWithPath: action.targetPath)
                    let stageDir = fm.temporaryDirectory.appendingPathComponent("hm-dir-trash-\(UUID().uuidString)")
                    do {
                        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
                        let copyURL = stageDir.appendingPathComponent(srcURL.lastPathComponent)
                        try fm.copyItem(at: srcURL, to: copyURL)
                        try fm.trashItem(at: copyURL, resultingItemURL: nil)
                        try? fm.removeItem(at: stageDir)
                    } catch {
                        try? fm.removeItem(at: stageDir)
                        report.failures.append((action.relPath, "备份失败：\(error.localizedDescription)"))
                        if stopOnFirstError { return report }
                        continue
                    }
                }

                let res = action.sourcePath.withCString { sp in
                    action.targetPath.withCString { tp in
                        hm_dir_atomic_copy(sp, tp)
                    }
                }
                let ok = res.ok != 0
                let errMsg = res.message.map { String(cString: $0) } ?? "未知错误"
                hm_save_result_free(res)

                if ok {
                    if action.kind == .create { report.createdCount += 1 } else { report.overwrittenCount += 1 }
                } else {
                    report.failures.append((action.relPath, errMsg))
                    if stopOnFirstError { return report }
                }
            }
        }
        return report
    }

    private func decodeSlice(base: UnsafePointer<UInt8>?, offset: Int, len: Int) -> String {
        guard let base = base, len > 0 else { return "" }
        let buf = UnsafeBufferPointer(start: base.advanced(by: offset), count: len)
        return String(decoding: buf, as: UTF8.self)
    }
}
