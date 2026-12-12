import Foundation
import HarmonyMergeCABI
import HarmonyMergeUniFFI

struct SpanUTF8 {
    let start: Int
    let len: Int
    let kind: UInt32
}

struct RenderedRow {
    let unifiedRow: Int
    let leftLine: Int?
    let rightLine: Int?
    let leftKind: UInt32
    let rightKind: UInt32
    let hunkIndex: Int?
    let leftText: String
    let rightText: String
    let leftInlineSpans: [SpanUTF8]
    let rightInlineSpans: [SpanUTF8]
    let leftSyntaxSpans: [SpanUTF8]
    let rightSyntaxSpans: [SpanUTF8]
    let inlineCircuitBroken: Bool
}

struct HunkItem {
    let leftStart: Int
    let leftCount: Int
    let rightStart: Int
    let rightCount: Int
    let unifiedStart: Int
    let unifiedCount: Int
    let kind: UInt32

    var unifiedEnd: Int { unifiedStart + unifiedCount }
}

enum MergeDir: UInt32 {
    case leftToRight = 0
    case rightToLeft = 1
}

enum BackupPolicy: UInt32 {
    case none = 0
    case bakFile = 1
    case trash = 2
}

struct SideMeta {
    let path: String?
    let encodingName: String
    let lineEnding: String
    let isBinary: Bool
    let isDirty: Bool
    let isReadOnly: Bool
    let languageID: UInt32
}

struct MergeAllPreviewInfo {
    let hunkCount: Int
    let addedLines: Int
    let modifiedLines: Int
    let deletedLines: Int
    let addedRanges: String
    let modifiedRanges: String
    let deletedRanges: String
    let targetDirty: Bool
    let targetExternalChanged: Bool
    let targetDiskMtimeSecs: UInt64
}

struct ExternalChangeStatus {
    let changed: Bool
    let existsOnDisk: Bool
    let currentMtimeSecs: UInt64
    let currentFileSize: UInt64
}

struct SearchMatchItem: Equatable {
    let side: Int // 0 = left, 1 = right
    let lineIndex: Int
    let byteStart: Int
    let byteLen: Int
}

struct SyncLinkItem: Equatable {
    let leftLine: Int
    let rightLine: Int
    let unifiedRow: Int
}

struct IgnoreConfig: Equatable {
    var ignoreLeadingTrailingWhitespace: Bool = false
    var ignoreAllWhitespace: Bool = false
    var ignoreInlineWhitespaceChanges: Bool = false
    var ignoreCase: Bool = false
    var ignoreLineEndings: Bool = true
    var regexPattern: String = ""

    var hasAnyRule: Bool {
        ignoreLeadingTrailingWhitespace
            || ignoreAllWhitespace
            || ignoreInlineWhitespaceChanges
            || ignoreCase
            || !ignoreLineEndings
            || !regexPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum SyntaxLanguageOption: UInt32, CaseIterable {
    case plainText = 0
    case java = 1
    case python = 2
    case json = 3
    case yaml = 4
    case sql = 5
    case markdown = 6

    var displayName: String {
        switch self {
        case .plainText: return "Plain Text"
        case .java: return "Java"
        case .python: return "Python"
        case .json: return "JSON"
        case .yaml: return "YAML"
        case .sql: return "SQL"
        case .markdown: return "Markdown"
        }
    }
}

/// Safe Swift wrapper around the Rust C ABI session handle (zero-serialization hot path).
final class RustDiffSession {
    private var handle: OpaquePointer?
    private(set) var hunks: [HunkItem] = []
    private(set) var syncLinks: [SyncLinkItem] = []
    private(set) var summary: HmDiffSummary = HmDiffSummary(
        total_unified_rows: 0,
        hunk_count: 0,
        added_lines: 0,
        deleted_lines: 0,
        modified_lines: 0,
        left_highlight_downgraded: 0,
        right_highlight_downgraded: 0
    )

    init(left: String, right: String, languageID: UInt32 = 1) {
        let lBytes = Array(left.utf8)
        let rBytes = Array(right.utf8)
        self.handle = lBytes.withUnsafeBufferPointer { lb in
            rBytes.withUnsafeBufferPointer { rb in
                hm_session_create_from_utf8(lb.baseAddress, lb.count, rb.baseAddress, rb.count, languageID)
            }
        }
        reloadMetadata()
    }

    init?(leftPath: String, rightPath: String, languageID: UInt32 = 0) {
        let h = leftPath.withCString { lp in
            rightPath.withCString { rp in
                hm_session_create_from_files(lp, rp, languageID)
            }
        }
        guard let valid = h else { return nil }
        self.handle = valid
        reloadMetadata()
    }

    init(syntheticLines: UInt32, changePercent: UInt32, includeEdgeCases: Bool = true, languageID: UInt32 = 1) {
        self.handle = hm_session_create_synthetic_code(
            syntheticLines,
            changePercent,
            includeEdgeCases ? 1 : 0,
            languageID
        )
        reloadMetadata()
    }

    init(manyHunks: UInt32) {
        self.handle = hm_session_create_many_hunks(manyHunks)
        reloadMetadata()
    }

    deinit {
        if let h = handle {
            hm_session_free(h)
        }
    }

    var totalUnifiedRows: Int { Int(summary.total_unified_rows) }

    func reloadMetadata() {
        guard let h = handle else { return }
        summary = hm_session_summary(h)
        let buf = hm_session_export_hunks_flat(h)
        defer { hm_hunk_buffer_free(buf) }

        hunks.removeAll(keepingCapacity: true)
        if let ptr = buf.ptr, buf.len > 0 {
            let count = Int(buf.len)
            hunks.reserveCapacity(count)
            for i in 0..<count {
                let raw = ptr[i]
                hunks.append(
                    HunkItem(
                        leftStart: Int(raw.left_start),
                        leftCount: Int(raw.left_count),
                        rightStart: Int(raw.right_start),
                        rightCount: Int(raw.right_count),
                        unifiedStart: Int(raw.unified_start),
                        unifiedCount: Int(raw.unified_count),
                        kind: raw.kind
                    )
                )
            }
        }

        let linkBuf = hm_session_export_sync_links(h)
        defer { hm_sync_links_free(linkBuf) }
        syncLinks.removeAll(keepingCapacity: true)
        if let lPtr = linkBuf.ptr, linkBuf.len > 0 {
            syncLinks.reserveCapacity(Int(linkBuf.len))
            for i in 0..<Int(linkBuf.len) {
                let raw = lPtr[i]
                syncLinks.append(
                    SyncLinkItem(
                        leftLine: Int(raw.left_line),
                        rightLine: Int(raw.right_line),
                        unifiedRow: Int(raw.unified_row)
                    )
                )
            }
        }
    }

    func visibleHunkIndexRange(startRow: Int, endRow: Int) -> Range<Int> {
        guard !hunks.isEmpty, endRow > startRow else { return 0..<0 }
        var lo = 0
        var hi = hunks.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if hunks[mid].unifiedEnd <= startRow {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let first = lo
        lo = first
        hi = hunks.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if hunks[mid].unifiedStart < endRow {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return first..<lo
    }

    func fetchViewport(startRow: Int, count: Int) -> [RenderedRow] {
        guard let h = handle, count > 0, startRow >= 0 else { return [] }
        let batch = hm_session_fetch_viewport(h, UInt32(startRow), UInt32(count))
        defer { hm_viewport_batch_free(batch) }

        guard let rowsPtr = batch.rows, batch.row_count > 0 else { return [] }
        let textBase = batch.text_bytes
        let inlineBase = batch.inline_spans
        let syntaxBase = batch.syntax_spans
        let rowCount = Int(batch.row_count)

        var result: [RenderedRow] = []
        result.reserveCapacity(rowCount)

        for i in 0..<rowCount {
            let m = rowsPtr[i]
            let leftText = decodeSlice(base: textBase, offset: Int(m.left_text_offset), len: Int(m.left_text_len))
            let rightText = decodeSlice(base: textBase, offset: Int(m.right_text_offset), len: Int(m.right_text_len))

            result.append(
                RenderedRow(
                    unifiedRow: Int(m.unified_row),
                    leftLine: m.left_line == HM_NO_LINE ? nil : Int(m.left_line),
                    rightLine: m.right_line == HM_NO_LINE ? nil : Int(m.right_line),
                    leftKind: m.left_kind,
                    rightKind: m.right_kind,
                    hunkIndex: m.hunk_index == HM_NO_LINE ? nil : Int(m.hunk_index),
                    leftText: leftText,
                    rightText: rightText,
                    leftInlineSpans: copySpans(base: inlineBase, offset: Int(m.left_inline_offset), count: Int(m.left_inline_count)),
                    rightInlineSpans: copySpans(base: inlineBase, offset: Int(m.right_inline_offset), count: Int(m.right_inline_count)),
                    leftSyntaxSpans: copySpans(base: syntaxBase, offset: Int(m.left_syntax_offset), count: Int(m.left_syntax_count)),
                    rightSyntaxSpans: copySpans(base: syntaxBase, offset: Int(m.right_syntax_offset), count: Int(m.right_syntax_count)),
                    inlineCircuitBroken: (m.flags & 1) != 0
                )
            )
        }
        return result
    }

    // MARK: - Editing & Background Recompute

    @discardableResult
    func applyLineEditFast(isRight: Bool, lineIndex: Int, utf16Start: Int, utf16DeletedLen: Int, inserted: String) -> UInt64 {
        guard let h = handle else { return 0 }
        let bytes = Array(inserted.utf8)
        return bytes.withUnsafeBufferPointer { buf in
            hm_session_apply_line_utf16_edit(
                h,
                isRight ? 1 : 0,
                UInt32(max(0, lineIndex)),
                UInt32(max(0, utf16Start)),
                UInt32(max(0, utf16DeletedLen)),
                buf.baseAddress,
                buf.count
            )
        }
    }

    @discardableResult
    func recomputeGeneration(_ gen: UInt64) -> Bool {
        guard let h = handle else { return false }
        let committed = hm_session_recompute_generation(h, gen) != 0
        if committed {
            reloadMetadata()
        }
        return committed
    }

    func applyLineEdit(isRight: Bool, lineIndex: Int, utf16Start: Int, utf16DeletedLen: Int, inserted: String, onRecomputed: (() -> Void)? = nil) {
        let gen = applyLineEditFast(
            isRight: isRight,
            lineIndex: lineIndex,
            utf16Start: utf16Start,
            utf16DeletedLen: utf16DeletedLen,
            inserted: inserted
        )
        scheduleRecompute(gen: gen, onRecomputed: onRecomputed)
    }

    func applyRangeEdit(
        isRight: Bool,
        startLine: Int,
        startUTF16: Int,
        endLine: UInt32,
        endUTF16: Int,
        inserted: String,
        onRecomputed: (() -> Void)? = nil
    ) {
        guard let h = handle else { return }
        let bytes = Array(inserted.utf8)
        let gen = bytes.withUnsafeBufferPointer { buf in
            hm_session_apply_range_utf16_edit(
                h,
                isRight ? 1 : 0,
                UInt32(max(0, startLine)),
                UInt32(max(0, startUTF16)),
                endLine,
                UInt32(max(0, endUTF16)),
                buf.baseAddress,
                buf.count
            )
        }
        scheduleRecompute(gen: gen, onRecomputed: onRecomputed)
    }

    private func scheduleRecompute(gen: UInt64, onRecomputed: (() -> Void)?) {
        if totalUnifiedRows <= 10_000 {
            _ = recomputeGeneration(gen)
            onRecomputed?()
        } else {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self, let h = self.handle else { return }
                if hm_session_recompute_generation(h, gen) != 0 {
                    DispatchQueue.main.async {
                        self.reloadMetadata()
                        onRecomputed?()
                    }
                }
            }
        }
    }

    // MARK: - Phase 2: Merge, Undo/Redo, Meta, Files, Ignore Rules, Search/Replace

    @discardableResult
    func mergeHunk(index: Int, direction: MergeDir) -> Bool {
        guard let h = handle, index >= 0 else { return false }
        let ok = hm_session_merge_hunk(h, UInt32(index), direction.rawValue) != 0
        if ok { reloadMetadata() }
        return ok
    }

    @discardableResult
    func mergeUnifiedRange(startRow: Int, endRow: Int, direction: MergeDir) -> Bool {
        guard let h = handle else { return false }
        let ok = hm_session_merge_unified_range(h, UInt32(max(0, startRow)), UInt32(max(0, endRow)), direction.rawValue) != 0
        if ok { reloadMetadata() }
        return ok
    }

    func previewMergeAll(direction: MergeDir) -> MergeAllPreviewInfo {
        guard let h = handle else {
            return MergeAllPreviewInfo(hunkCount: 0, addedLines: 0, modifiedLines: 0, deletedLines: 0, addedRanges: "", modifiedRanges: "", deletedRanges: "", targetDirty: false, targetExternalChanged: false, targetDiskMtimeSecs: 0)
        }
        let raw = hm_session_preview_merge_all(h, direction.rawValue)
        defer { hm_merge_all_preview_free(raw) }
        return MergeAllPreviewInfo(
            hunkCount: Int(raw.hunk_count),
            addedLines: Int(raw.added_lines),
            modifiedLines: Int(raw.modified_lines),
            deletedLines: Int(raw.deleted_lines),
            addedRanges: raw.added_ranges.map { String(cString: $0) } ?? "",
            modifiedRanges: raw.modified_ranges.map { String(cString: $0) } ?? "",
            deletedRanges: raw.deleted_ranges.map { String(cString: $0) } ?? "",
            targetDirty: raw.target_dirty != 0,
            targetExternalChanged: raw.target_external_changed != 0,
            targetDiskMtimeSecs: raw.target_disk_mtime_secs
        )
    }

    @discardableResult
    func mergeAll(direction: MergeDir) -> Bool {
        guard let h = handle else { return false }
        let ok = hm_session_merge_all(h, direction.rawValue) != 0
        if ok { reloadMetadata() }
        return ok
    }

    func undo() -> (side: Int, label: String)? {
        guard let h = handle else { return nil }
        var side: UInt32 = 0
        guard let cStr = hm_session_undo(h, &side) else { return nil }
        defer { hm_string_free(cStr) }
        reloadMetadata()
        return (Int(side), String(cString: cStr))
    }

    func redo() -> (side: Int, label: String)? {
        guard let h = handle else { return nil }
        var side: UInt32 = 0
        guard let cStr = hm_session_redo(h, &side) else { return nil }
        defer { hm_string_free(cStr) }
        reloadMetadata()
        return (Int(side), String(cString: cStr))
    }

    func canUndoRedo() -> (canUndo: Bool, canRedo: Bool) {
        guard let h = handle else { return (false, false) }
        var u: UInt32 = 0
        var r: UInt32 = 0
        hm_session_can_undo_redo(h, &u, &r)
        return (u != 0, r != 0)
    }

    func sideMeta(isRight: Bool) -> SideMeta {
        guard let h = handle else {
            return SideMeta(path: nil, encodingName: "UTF-8", lineEnding: "LF", isBinary: false, isDirty: false, isReadOnly: false, languageID: 0)
        }
        let raw = hm_session_side_meta(h, isRight ? 1 : 0)
        defer { hm_side_meta_free(raw) }
        return SideMeta(
            path: raw.path.map { String(cString: $0) },
            encodingName: raw.encoding_name.map { String(cString: $0) } ?? "UTF-8",
            lineEnding: raw.line_ending.map { String(cString: $0) } ?? "LF",
            isBinary: raw.is_binary != 0,
            isDirty: raw.is_dirty != 0,
            isReadOnly: raw.is_read_only != 0,
            languageID: raw.language_id
        )
    }

    func setReadOnly(isRight: Bool, readOnly: Bool) {
        guard let h = handle else { return }
        hm_session_set_read_only(h, isRight ? 1 : 0, readOnly ? 1 : 0)
    }

    func setLanguage(_ lang: SyntaxLanguageOption) {
        guard let h = handle else { return }
        hm_session_set_language(h, lang.rawValue)
        reloadMetadata()
    }

    func setAlgorithm(useMyers: Bool) {
        guard let h = handle else { return }
        hm_session_set_algorithm(h, useMyers ? 1 : 0)
        reloadMetadata()
    }

    @discardableResult
    func applyIgnoreConfig(_ cfg: IgnoreConfig) -> Bool {
        guard let h = handle else { return false }
        let ok = cfg.regexPattern.withCString { pat in
            hm_session_set_ignore_options(
                h,
                cfg.ignoreLeadingTrailingWhitespace ? 1 : 0,
                cfg.ignoreAllWhitespace ? 1 : 0,
                cfg.ignoreInlineWhitespaceChanges ? 1 : 0,
                cfg.ignoreCase ? 1 : 0,
                cfg.ignoreLineEndings ? 1 : 0,
                pat
            ) != 0
        }
        if ok { reloadMetadata() }
        return ok
    }

    @discardableResult
    func loadFile(isRight: Bool, path: String) -> Bool {
        guard let h = handle else { return false }
        let ok = path.withCString { ptr in
            hm_session_load_file_side(h, isRight ? 1 : 0, ptr) != 0
        }
        if ok { reloadMetadata() }
        return ok
    }

    func swapSides() {
        guard let h = handle else { return }
        hm_session_swap_sides(h)
        reloadMetadata()
    }

    func fullText(isRight: Bool) -> String {
        guard let h = handle, let ptr = hm_session_full_text(h, isRight ? 1 : 0) else { return "" }
        defer { hm_string_free(ptr) }
        return String(cString: ptr)
    }

    func checkExternalChange(isRight: Bool) -> ExternalChangeStatus {
        guard let h = handle else {
            return ExternalChangeStatus(changed: false, existsOnDisk: false, currentMtimeSecs: 0, currentFileSize: 0)
        }
        let raw = hm_session_check_external_change(h, isRight ? 1 : 0)
        return ExternalChangeStatus(
            changed: raw.changed != 0,
            existsOnDisk: raw.exists_on_disk != 0,
            currentMtimeSecs: raw.current_mtime_secs,
            currentFileSize: raw.current_file_size
        )
    }

    func readDiskText(isRight: Bool) -> String? {
        guard let h = handle, let ptr = hm_session_read_disk_text(h, isRight ? 1 : 0) else { return nil }
        defer { hm_string_free(ptr) }
        return String(cString: ptr)
    }

    /// Atomic save with optional macOS Trash backup (copies original to temp and recycles that copy
    /// so the live original stays untouched until atomic `rename` succeeds) or `.bak` sibling copy.
    func saveSide(isRight: Bool, overridePath: String? = nil, backup: BackupPolicy) -> Result<String, NSError> {
        guard let h = handle else {
            return .failure(NSError(domain: "HarmonyMerge", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效会话句柄"]))
        }

        let targetPath = overridePath ?? sideMeta(isRight: isRight).path
        if backup == .trash, let existingPath = targetPath, FileManager.default.fileExists(atPath: existingPath) {
            let srcURL = URL(fileURLWithPath: existingPath)
            let stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent("harmony-trash-backup-\(UUID().uuidString)")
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
        if let op = overridePath {
            raw = op.withCString { ptr in
                hm_session_save_side(h, isRight ? 1 : 0, ptr, backup.rawValue)
            }
        } else {
            raw = hm_session_save_side(h, isRight ? 1 : 0, nil, backup.rawValue)
        }
        defer { hm_save_result_free(raw) }
        let msg = raw.message.map { String(cString: $0) } ?? ""
        if raw.ok != 0 {
            return .success(msg)
        } else {
            return .failure(NSError(domain: "HarmonyMerge", code: -2, userInfo: [NSLocalizedDescriptionKey: msg]))
        }
    }

struct SearchRegexError: Error {
    let message: String
}

    func search(query: String, caseSensitive: Bool, useRegex: Bool, searchLeft: Bool, searchRight: Bool) -> Result<[SearchMatchItem], SearchRegexError> {
        guard let h = handle, !query.isEmpty else { return .success([]) }
        let raw = query.withCString { qPtr in
            hm_session_search(
                h,
                qPtr,
                caseSensitive ? 1 : 0,
                useRegex ? 1 : 0,
                searchLeft ? 1 : 0,
                searchRight ? 1 : 0
            )
        }
        defer { hm_search_result_free(raw) }
        if let errPtr = raw.error_message {
            return .failure(SearchRegexError(message: String(cString: errPtr)))
        }
        var items: [SearchMatchItem] = []
        if let ptr = raw.ptr, raw.len > 0 {
            items.reserveCapacity(Int(raw.len))
            for i in 0..<Int(raw.len) {
                let m = ptr[i]
                items.append(SearchMatchItem(side: Int(m.side), lineIndex: Int(m.line_idx), byteStart: Int(m.byte_start), byteLen: Int(m.byte_len)))
            }
        }
        return .success(items)
    }

    func unifiedRow(forSide isRight: Bool, lineIndex: Int) -> Int {
        guard let h = handle else { return 0 }
        return Int(hm_session_unified_row_for_side_line(h, isRight ? 1 : 0, UInt32(max(0, lineIndex))))
    }

    @discardableResult
    func replaceMatch(_ m: SearchMatchItem, with replacement: String) -> Bool {
        guard let h = handle else { return false }
        let ok = replacement.withCString { rPtr in
            hm_session_replace_match(
                h,
                UInt32(m.side),
                UInt32(m.lineIndex),
                UInt32(m.byteStart),
                UInt32(m.byteLen),
                rPtr
            ) != 0
        }
        if ok { reloadMetadata() }
        return ok
    }

    @discardableResult
    func replaceAll(query: String, replacement: String, caseSensitive: Bool, useRegex: Bool, searchLeft: Bool, searchRight: Bool) -> Int {
        guard let h = handle, !query.isEmpty else { return 0 }
        let count = query.withCString { qPtr in
            replacement.withCString { rPtr in
                hm_session_replace_all(
                    h,
                    qPtr,
                    rPtr,
                    caseSensitive ? 1 : 0,
                    useRegex ? 1 : 0,
                    searchLeft ? 1 : 0,
                    searchRight ? 1 : 0
                )
            }
        }
        if count > 0 { reloadMetadata() }
        return Int(count)
    }

    // MARK: - Phase 5: Manual Synchronization Links

    func addSyncLink(leftLine: Int, rightLine: Int) -> Result<String, NSError> {
        guard let h = handle, leftLine >= 0, rightLine >= 0 else {
            return .failure(NSError(domain: "HarmonyMerge", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的行号或会话"]))
        }
        let raw = hm_session_add_sync_link(h, UInt32(leftLine), UInt32(rightLine))
        defer { hm_save_result_free(raw) }
        let msg = raw.message.map { String(cString: $0) } ?? ""
        if raw.ok != 0 {
            reloadMetadata()
            return .success(msg)
        }
        return .failure(NSError(domain: "HarmonyMerge", code: -2, userInfo: [NSLocalizedDescriptionKey: msg]))
    }

    @discardableResult
    func removeSyncLink(leftLine: Int?, rightLine: Int?) -> Bool {
        guard let h = handle else { return false }
        let l = leftLine.map { UInt32(max(0, $0)) } ?? HM_NO_LINE
        let r = rightLine.map { UInt32(max(0, $0)) } ?? HM_NO_LINE
        let ok = hm_session_remove_sync_link(h, l, r) != 0
        if ok { reloadMetadata() }
        return ok
    }

    @discardableResult
    func clearSyncLinks() -> Bool {
        guard let h = handle else { return false }
        let ok = hm_session_clear_sync_links(h) != 0
        if ok { reloadMetadata() }
        return ok
    }

    // MARK: - Helpers

    private func decodeSlice(base: UnsafePointer<UInt8>?, offset: Int, len: Int) -> String {
        guard let base = base, len > 0 else { return "" }
        let buf = UnsafeBufferPointer(start: base.advanced(by: offset), count: len)
        return String(decoding: buf, as: UTF8.self)
    }

    private func copySpans(base: UnsafePointer<HmFlatSpan>?, offset: Int, count: Int) -> [SpanUTF8] {
        guard let base = base, count > 0 else { return [] }
        var out: [SpanUTF8] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let s = base[offset + i]
            out.append(SpanUTF8(start: Int(s.start), len: Int(s.len), kind: s.kind))
        }
        return out
    }

    /// Spike B cross-boundary transfer benchmark: UniFFI Vec<Record> vs flat C ABI direct pointer.
    static func benchmarkFFITransfer(hunkTarget: UInt32 = 100_000) {
        print("\n=== [Spike B Swift<->Rust FFI Benchmark] \(hunkTarget) Hunks: UniFFI vs Flat C ABI ===")

        let t0 = CFAbsoluteTimeGetCurrent()
        let uniffiSession = UniffiDiffSession.syntheticManyHunks(targetHunks: hunkTarget)
        let uniffiCreateMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let t1 = CFAbsoluteTimeGetCurrent()
        let uniffiHunks = uniffiSession.allHunks()
        let uniffiTransferMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0
        var uniffiChecksum: UInt64 = 0
        for h in uniffiHunks { uniffiChecksum &+= UInt64(h.unifiedStart) }

        let t2 = CFAbsoluteTimeGetCurrent()
        let cabiHandle = hm_session_create_many_hunks(hunkTarget)
        let cabiCreateMs = (CFAbsoluteTimeGetCurrent() - t2) * 1000.0

        let t3 = CFAbsoluteTimeGetCurrent()
        let flatBuf = hm_session_export_hunks_flat(cabiHandle)
        var cabiChecksum: UInt64 = 0
        if let ptr = flatBuf.ptr {
            let slice = UnsafeBufferPointer(start: ptr, count: Int(flatBuf.len))
            for h in slice { cabiChecksum &+= UInt64(h.unified_start) }
        }
        let cabiTransferMs = (CFAbsoluteTimeGetCurrent() - t3) * 1000.0
        hm_hunk_buffer_free(flatBuf)

        let t4 = CFAbsoluteTimeGetCurrent()
        for f in 0..<100 {
            _ = uniffiSession.visibleRows(startRow: UInt32(f * 50), count: 60)
        }
        let uniffiViewportPerFrameMs = ((CFAbsoluteTimeGetCurrent() - t4) * 1000.0) / 100.0

        let t5 = CFAbsoluteTimeGetCurrent()
        for f in 0..<100 {
            let batch = hm_session_fetch_viewport(cabiHandle, UInt32(f * 50), 60)
            hm_viewport_batch_free(batch)
        }
        let cabiViewportPerFrameMs = ((CFAbsoluteTimeGetCurrent() - t5) * 1000.0) / 100.0

        hm_session_free(cabiHandle)

        let uniffiRatio = (uniffiTransferMs / max(uniffiCreateMs, 0.001)) * 100.0
        let cabiRatio = (cabiTransferMs / max(cabiCreateMs, 0.001)) * 100.0
        let speedup = uniffiTransferMs / max(cabiTransferMs, 0.0001)

        print(String(format: "UniFFI  (%d hunks): diff+init=%.2f ms | transfer=%.2f ms (%.2f%% of diff) | viewport(60r)=%.3f ms/frame | checksum=%llu",
                     uniffiHunks.count, uniffiCreateMs, uniffiTransferMs, uniffiRatio, uniffiViewportPerFrameMs, uniffiChecksum))
        print(String(format: "C ABI   (%d hunks): diff+init=%.2f ms | transfer=%.2f ms (%.2f%% of diff) | viewport(60r)=%.3f ms/frame | checksum=%llu",
                     Int(flatBuf.len), cabiCreateMs, cabiTransferMs, cabiRatio, cabiViewportPerFrameMs, cabiChecksum))
        print(String(format: "Speedup (C ABI vs UniFFI hunks transfer): %.1fx | Checksum match: %@",
                     speedup, uniffiChecksum == cabiChecksum ? "YES" : "NO"))
    }
}
