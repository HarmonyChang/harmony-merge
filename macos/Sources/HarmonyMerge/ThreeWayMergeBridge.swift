import Foundation
import HarmonyMergeCABI

enum Merge3BlockKind: UInt32 {
    case equal = 0
    case leftOnly = 1
    case rightOnly = 2
    case bothSame = 3
    case conflict = 4
}

enum Merge3Resolution: UInt32 {
    case unresolved = 0
    case useLeft = 1
    case useRight = 2
    case useBase = 3
    case useBothLeftFirst = 4
    case useBothRightFirst = 5
    case custom = 6

    var shortLabel: String {
        switch self {
        case .unresolved: return "未解决"
        case .useLeft: return "已采左"
        case .useRight: return "已采右"
        case .useBase: return "留基线"
        case .useBothLeftFirst: return "左+右"
        case .useBothRightFirst: return "右+左"
        case .custom: return "自定义"
        }
    }
}

struct Merge3SummaryInfo {
    let totalUnifiedRows: Int
    let totalOutputLines: Int
    let blockCount: Int
    let conflictCount: Int
    let unresolvedConflictCount: Int
    let autoMergedCount: Int
    let isDirty: Bool
    let savedCleanly: Bool
    let canUndo: Bool
    let canRedo: Bool
}

struct Merge3BlockItem {
    let index: Int
    let baseStart: Int
    let baseCount: Int
    let leftStart: Int
    let leftCount: Int
    let rightStart: Int
    let rightCount: Int
    let unifiedStart: Int
    let unifiedCount: Int
    let outStart: Int
    let outCount: Int
    let kind: Merge3BlockKind
    let resolution: Merge3Resolution

    var unifiedEnd: Int { unifiedStart + unifiedCount }
    var outEnd: Int { outStart + outCount }
    var isUnresolvedConflict: Bool { kind == .conflict && resolution == .unresolved }
}

struct Merge3RowItem {
    let unifiedRow: Int
    let blockIndex: Int
    let blockKind: Merge3BlockKind
    let resolution: Merge3Resolution
    let leftLine: Int?
    let baseLine: Int?
    let rightLine: Int?
    let leftText: String
    let baseText: String
    let rightText: String
    let leftIsFiller: Bool
    let baseIsFiller: Bool
    let rightIsFiller: Bool
}

struct Merge3OutputLineItem {
    let lineIndex: Int
    let blockIndex: Int
    let blockKind: Merge3BlockKind
    let resolution: Merge3Resolution
    let text: String
}

/// Safe Swift wrapper around Rust `ThreeWayMergeSession` (`BASE` / `LOCAL` / `REMOTE` -> `MERGED`).
final class RustThreeWaySession {
    private var handle: OpaquePointer?

    let baseLabel: String
    let leftLabel: String
    let rightLabel: String
    private(set) var outputPath: String?

    private(set) var summary: Merge3SummaryInfo = Merge3SummaryInfo(
        totalUnifiedRows: 0,
        totalOutputLines: 0,
        blockCount: 0,
        conflictCount: 0,
        unresolvedConflictCount: 0,
        autoMergedCount: 0,
        isDirty: false,
        savedCleanly: false,
        canUndo: false,
        canRedo: false
    )
    private(set) var blocks: [Merge3BlockItem] = []

    init?(
        basePath: String,
        leftPath: String,
        rightPath: String,
        outputPath: String?,
        baseLabel: String? = nil,
        leftLabel: String? = nil,
        rightLabel: String? = nil
    ) {
        self.baseLabel = baseLabel ?? (basePath as NSString).abbreviatingWithTildeInPath
        self.leftLabel = leftLabel ?? (leftPath as NSString).abbreviatingWithTildeInPath
        self.rightLabel = rightLabel ?? (rightPath as NSString).abbreviatingWithTildeInPath
        self.outputPath = outputPath

        let h: OpaquePointer? = basePath.withCString { bp in
            leftPath.withCString { lp in
                rightPath.withCString { rp in
                    if let op = outputPath, !op.isEmpty {
                        return op.withCString { opPtr in
                            hm_merge3_create_from_files(bp, lp, rp, opPtr)
                        }
                    } else {
                        return hm_merge3_create_from_files(bp, lp, rp, nil)
                    }
                }
            }
        }
        guard let valid = h else { return nil }
        self.handle = valid
        reloadMetadata()
    }

    init(
        baseText: String,
        leftText: String,
        rightText: String,
        baseLabel: String = "BASE (公共祖先)",
        leftLabel: String = "LOCAL (左侧 / Ours)",
        rightLabel: String = "REMOTE (右侧 / Theirs)",
        outputPath: String? = nil
    ) {
        self.baseLabel = baseLabel
        self.leftLabel = leftLabel
        self.rightLabel = rightLabel
        self.outputPath = outputPath

        let h: OpaquePointer? = baseText.withCString { bPtr in
            leftText.withCString { lPtr in
                rightText.withCString { rPtr in
                    if let op = outputPath, !op.isEmpty {
                        return op.withCString { opPtr in
                            hm_merge3_create_from_strings(bPtr, lPtr, rPtr, opPtr)
                        }
                    } else {
                        return hm_merge3_create_from_strings(bPtr, lPtr, rPtr, nil)
                    }
                }
            }
        }
        self.handle = h
        reloadMetadata()
    }

    deinit {
        if let h = handle {
            hm_merge3_free(h)
        }
    }

    var conflictBlocks: [Merge3BlockItem] {
        blocks.filter { $0.kind == .conflict }
    }

    func reloadMetadata() {
        guard let h = handle else { return }
        let raw = hm_merge3_summary(h)
        summary = Merge3SummaryInfo(
            totalUnifiedRows: Int(raw.total_unified_rows),
            totalOutputLines: Int(raw.total_output_lines),
            blockCount: Int(raw.block_count),
            conflictCount: Int(raw.conflict_count),
            unresolvedConflictCount: Int(raw.unresolved_conflict_count),
            autoMergedCount: Int(raw.auto_merged_count),
            isDirty: raw.is_dirty != 0,
            savedCleanly: raw.saved_cleanly != 0,
            canUndo: raw.can_undo != 0,
            canRedo: raw.can_redo != 0
        )

        let buf = hm_merge3_export_blocks(h)
        defer { hm_merge3_blocks_free(buf) }
        blocks.removeAll(keepingCapacity: true)
        if let ptr = buf.ptr, buf.len > 0 {
            blocks.reserveCapacity(Int(buf.len))
            for i in 0..<Int(buf.len) {
                let b = ptr[i]
                blocks.append(
                    Merge3BlockItem(
                        index: i,
                        baseStart: Int(b.base_start),
                        baseCount: Int(b.base_count),
                        leftStart: Int(b.left_start),
                        leftCount: Int(b.left_count),
                        rightStart: Int(b.right_start),
                        rightCount: Int(b.right_count),
                        unifiedStart: Int(b.unified_start),
                        unifiedCount: Int(b.unified_count),
                        outStart: Int(b.out_start),
                        outCount: Int(b.out_count),
                        kind: Merge3BlockKind(rawValue: b.kind) ?? .equal,
                        resolution: Merge3Resolution(rawValue: b.resolution) ?? .unresolved
                    )
                )
            }
        }
    }

    func fetchViewportRows(startRow: Int, endRow: Int) -> [Merge3RowItem] {
        guard let h = handle, endRow > startRow else { return [] }
        let batch = hm_merge3_get_viewport_rows(h, UInt32(max(0, startRow)), UInt32(max(0, endRow)))
        defer { hm_merge3_row_batch_free(batch) }
        guard let ptr = batch.rows, batch.row_count > 0 else { return [] }

        var out: [Merge3RowItem] = []
        out.reserveCapacity(Int(batch.row_count))
        for i in 0..<Int(batch.row_count) {
            let r = ptr[i]
            out.append(
                Merge3RowItem(
                    unifiedRow: Int(r.unified_row),
                    blockIndex: Int(r.block_index),
                    blockKind: Merge3BlockKind(rawValue: r.block_kind) ?? .equal,
                    resolution: Merge3Resolution(rawValue: r.resolution) ?? .unresolved,
                    leftLine: r.left_line == HM_NO_LINE ? nil : Int(r.left_line),
                    baseLine: r.base_line == HM_NO_LINE ? nil : Int(r.base_line),
                    rightLine: r.right_line == HM_NO_LINE ? nil : Int(r.right_line),
                    leftText: decodeSlice(batch.text_bytes, offset: Int(r.left_text_offset), len: Int(r.left_text_len)),
                    baseText: decodeSlice(batch.text_bytes, offset: Int(r.base_text_offset), len: Int(r.base_text_len)),
                    rightText: decodeSlice(batch.text_bytes, offset: Int(r.right_text_offset), len: Int(r.right_text_len)),
                    leftIsFiller: (r.flags & 1) != 0,
                    baseIsFiller: (r.flags & 2) != 0,
                    rightIsFiller: (r.flags & 4) != 0
                )
            )
        }
        return out
    }

    func fetchOutputLines(startLine: Int, endLine: Int) -> [Merge3OutputLineItem] {
        guard let h = handle, endLine > startLine else { return [] }
        let batch = hm_merge3_get_output_lines(h, UInt32(max(0, startLine)), UInt32(max(0, endLine)))
        defer { hm_merge3_output_batch_free(batch) }
        guard let ptr = batch.lines, batch.line_count > 0 else { return [] }

        var out: [Merge3OutputLineItem] = []
        out.reserveCapacity(Int(batch.line_count))
        for i in 0..<Int(batch.line_count) {
            let l = ptr[i]
            out.append(
                Merge3OutputLineItem(
                    lineIndex: Int(l.line_index),
                    blockIndex: Int(l.block_index),
                    blockKind: Merge3BlockKind(rawValue: l.block_kind) ?? .equal,
                    resolution: Merge3Resolution(rawValue: l.resolution) ?? .unresolved,
                    text: decodeSlice(batch.text_bytes, offset: Int(l.text_offset), len: Int(l.text_len))
                )
            )
        }
        return out
    }

    func fullOutputText() -> String {
        guard let h = handle, let ptr = hm_merge3_get_full_output(h) else { return "" }
        defer { hm_string_free(ptr) }
        return String(cString: ptr)
    }

    @discardableResult
    func resolveBlock(_ blockIndex: Int, resolution: Merge3Resolution) -> Bool {
        guard let h = handle, blockIndex >= 0 else { return false }
        let ok = hm_merge3_resolve_block(h, UInt32(blockIndex), resolution.rawValue) != 0
        if ok { reloadMetadata() }
        return ok
    }

    @discardableResult
    func resolveAllUnresolvedConflicts(resolution: Merge3Resolution) -> Int {
        guard let h = handle else { return 0 }
        let cnt = Int(hm_merge3_resolve_all_conflicts(h, resolution.rawValue))
        if cnt > 0 { reloadMetadata() }
        return cnt
    }

    @discardableResult
    func setBlockCustomText(_ blockIndex: Int, text: String) -> Bool {
        guard let h = handle, blockIndex >= 0 else { return false }
        let ok = text.withCString { ptr in
            hm_merge3_set_block_custom_text(h, UInt32(blockIndex), ptr) != 0
        }
        if ok { reloadMetadata() }
        return ok
    }

    @discardableResult
    func editOutputLine(_ lineIndex: Int, newText: String) -> Bool {
        guard let h = handle, lineIndex >= 0 else { return false }
        let ok = newText.withCString { ptr in
            hm_merge3_edit_output_line(h, UInt32(lineIndex), ptr) != 0
        }
        if ok { reloadMetadata() }
        return ok
    }

    @discardableResult
    func undo() -> Bool {
        guard let h = handle else { return false }
        let ok = hm_merge3_undo(h) != 0
        if ok { reloadMetadata() }
        return ok
    }

    @discardableResult
    func redo() -> Bool {
        guard let h = handle else { return false }
        let ok = hm_merge3_redo(h) != 0
        if ok { reloadMetadata() }
        return ok
    }

    func saveOutput(
        overridePath: String? = nil,
        backup: BackupPolicy,
        allowUnresolved: Bool
    ) -> Result<String, NSError> {
        guard let h = handle else {
            return .failure(NSError(domain: "HarmonyMerge", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效三路合并会话"]))
        }
        let targetPath = overridePath ?? outputPath
        if backup == .trash, let existingPath = targetPath, FileManager.default.fileExists(atPath: existingPath) {
            let srcURL = URL(fileURLWithPath: existingPath)
            let stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent("harmony-m3-trash-\(UUID().uuidString)")
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                let copyURL = stagingDir.appendingPathComponent(srcURL.lastPathComponent)
                try FileManager.default.copyItem(at: srcURL, to: copyURL)
                try FileManager.default.trashItem(at: copyURL, resultingItemURL: nil)
                try? FileManager.default.removeItem(at: stagingDir)
            } catch {
                try? FileManager.default.removeItem(at: stagingDir)
                return .failure(error as NSError)
            }
        }

        let raw: HmSaveResult
        if let op = overridePath, !op.isEmpty {
            raw = op.withCString { ptr in
                hm_merge3_save(h, ptr, backup.rawValue, allowUnresolved ? 1 : 0)
            }
        } else {
            raw = hm_merge3_save(h, nil, backup.rawValue, allowUnresolved ? 1 : 0)
        }
        defer { hm_save_result_free(raw) }
        let msg = raw.message.map { String(cString: $0) } ?? ""
        if raw.ok != 0 {
            self.outputPath = msg
            reloadMetadata()
            return .success(msg)
        }
        return .failure(NSError(domain: "HarmonyMerge", code: -2, userInfo: [NSLocalizedDescriptionKey: msg]))
    }

    private func decodeSlice(_ base: UnsafePointer<UInt8>?, offset: Int, len: Int) -> String {
        guard let base, len > 0 else { return "" }
        let buf = UnsafeBufferPointer(start: base.advanced(by: offset), count: len)
        return String(decoding: buf, as: UTF8.self)
    }

    /// Rich interactive sample three-way merge demonstrating clean auto-merge + real conflicts.
    static func makeSample() -> RustThreeWaySession {
        let base = """
        package com.harmony.sync;

        import java.time.Duration;

        public class MergeScheduler {
            private int maxRetries = 3;
            private Duration timeout = Duration.ofSeconds(15);
            private String region = "us-west";

            public void schedule(Task task) {
                log.info("queue task {}", task.id());
                executor.submit(task);
            }

            public String healthCheck() {
                return "OK";
            }
        }
        """

        let left = """
        package com.harmony.sync;

        import java.time.Duration;
        import java.util.concurrent.Executors;

        public class MergeScheduler {
            private int maxRetries = 5;
            private Duration timeout = Duration.ofSeconds(30);
            private String region = "ap-shanghai";

            public void schedule(Task task) {
                log.info("queue priority task {}", task.id());
                executor.submit(task);
            }

            public String healthCheck() {
                return "OK";
            }
        }
        """

        let right = """
        package com.harmony.sync;

        import java.time.Duration;

        public class MergeScheduler {
            private int maxRetries = 8;
            private Duration timeout = Duration.ofSeconds(30);
            private String region = "us-west";

            public void schedule(Task task) {
                log.info("queue task {}", task.id());
                metrics.increment("scheduled");
                executor.submit(task);
            }

            public String healthCheck() {
                return "HEALTHY";
            }
        }
        """

        return RustThreeWaySession(
            baseText: base,
            leftText: left,
            rightText: right,
            baseLabel: "BASE · MergeScheduler.java (祖先)",
            leftLabel: "LOCAL · feature/priority (Ours)",
            rightLabel: "REMOTE · release/metrics (Theirs)",
            outputPath: nil
        )
    }
}
