use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};

use imara_diff::{Algorithm, Diff, InternedInput};
use similar::{ChangeTag, TextDiff};

use crate::buffer::TextBuffer;
use crate::ignore::CompiledIgnoreRules;

/// Circuit breaker for inline char/word diff to prevent quadratic blowups on minified JSON (SPEC 2.1).
pub const INLINE_DIFF_MAX_LINE_BYTES: usize = 4_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum DiffAlgorithmChoice {
    Histogram = 0,
    Myers = 1,
}

impl From<DiffAlgorithmChoice> for Algorithm {
    fn from(value: DiffAlgorithmChoice) -> Self {
        match value {
            DiffAlgorithmChoice::Histogram => Algorithm::Histogram,
            DiffAlgorithmChoice::Myers => Algorithm::Myers,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum HunkKind {
    Added = 1,
    Deleted = 2,
    Modified = 3,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub struct DiffHunk {
    pub left_start: u32,
    pub left_count: u32,
    pub right_start: u32,
    pub right_count: u32,
    pub unified_start: u32,
    pub unified_count: u32,
    pub kind: u32,
    pub _reserved: u32,
}

impl DiffHunk {
    #[inline]
    pub fn hunk_kind(&self) -> HunkKind {
        match self.kind {
            1 => HunkKind::Added,
            2 => HunkKind::Deleted,
            _ => HunkKind::Modified,
        }
    }

    #[inline]
    pub fn unified_end(&self) -> u32 {
        self.unified_start + self.unified_count
    }

    #[inline]
    pub fn left_end(&self) -> u32 {
        self.left_start + self.left_count
    }

    #[inline]
    pub fn right_end(&self) -> u32 {
        self.right_start + self.right_count
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum RowKind {
    Equal = 0,
    Added = 1,
    Deleted = 2,
    Modified = 3,
    Filler = 4,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UnifiedRowMapping {
    pub unified_row: u32,
    pub left_line: Option<u32>,
    pub right_line: Option<u32>,
    pub left_kind: RowKind,
    pub right_kind: RowKind,
    pub hunk_index: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub struct ByteSpan {
    pub start: u32,
    pub len: u32,
}

/// Manual alignment anchor (Synchronization Link) pinning `left_line` to `right_line`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
#[repr(C)]
pub struct SyncLink {
    pub left_line: u32,
    pub right_line: u32,
}

#[derive(Debug, Clone, Default)]
pub struct InlineDiffSpans {
    pub left_spans: Vec<ByteSpan>,
    pub right_spans: Vec<ByteSpan>,
    pub circuit_broken: bool,
}

#[derive(Debug, Clone)]
pub struct DiffResult {
    pub hunks: Vec<DiffHunk>,
    pub total_unified_rows: u32,
    pub left_line_count: u32,
    pub right_line_count: u32,
    pub added_lines: u32,
    pub deleted_lines: u32,
    pub modified_lines: u32,
    inline_cache: HashMap<(u32, u32), InlineDiffSpans>,
}

impl DiffResult {
    pub fn empty() -> Self {
        Self {
            hunks: Vec::new(),
            total_unified_rows: 0,
            left_line_count: 0,
            right_line_count: 0,
            added_lines: 0,
            deleted_lines: 0,
            modified_lines: 0,
            inline_cache: HashMap::new(),
        }
    }

    /// O(log H) lookup mapping any unified row (filler-row aligned) to left/right line indices.
    pub fn map_unified_row(&self, unified_row: u32) -> Option<UnifiedRowMapping> {
        if unified_row >= self.total_unified_rows {
            return None;
        }
        // Binary search for the first hunk whose unified_end > unified_row
        let idx = self
            .hunks
            .partition_point(|h| h.unified_end() <= unified_row);

        if idx < self.hunks.len() {
            let h = &self.hunks[idx];
            if unified_row >= h.unified_start {
                let offset = unified_row - h.unified_start;
                let left_line = if offset < h.left_count {
                    Some(h.left_start + offset)
                } else {
                    None
                };
                let right_line = if offset < h.right_count {
                    Some(h.right_start + offset)
                } else {
                    None
                };
                let (left_kind, right_kind) = match h.hunk_kind() {
                    HunkKind::Added => (RowKind::Filler, RowKind::Added),
                    HunkKind::Deleted => (RowKind::Deleted, RowKind::Filler),
                    HunkKind::Modified => (
                        if left_line.is_some() {
                            RowKind::Modified
                        } else {
                            RowKind::Filler
                        },
                        if right_line.is_some() {
                            RowKind::Modified
                        } else {
                            RowKind::Filler
                        },
                    ),
                };
                return Some(UnifiedRowMapping {
                    unified_row,
                    left_line,
                    right_line,
                    left_kind,
                    right_kind,
                    hunk_index: Some(idx as u32),
                });
            }
        }

        // Otherwise unified_row is in the Equal gap before hunk `idx` (or after all hunks).
        let (prev_u_end, prev_l_end, prev_r_end) = if idx == 0 {
            (0, 0, 0)
        } else {
            let prev = &self.hunks[idx - 1];
            (prev.unified_end(), prev.left_end(), prev.right_end())
        };
        let delta = unified_row - prev_u_end;
        Some(UnifiedRowMapping {
            unified_row,
            left_line: Some(prev_l_end + delta),
            right_line: Some(prev_r_end + delta),
            left_kind: RowKind::Equal,
            right_kind: RowKind::Equal,
            hunk_index: None,
        })
    }

    /// O(log H) range query returning slice of hunks intersecting `[start_row, end_row)`.
    pub fn visible_hunk_range(&self, start_row: u32, end_row: u32) -> (usize, usize) {
        let first = self
            .hunks
            .partition_point(|h| h.unified_end() <= start_row);
        let last = self
            .hunks
            .partition_point(|h| h.unified_start < end_row);
        (first, last)
    }

    /// Lazy-compute and cache inline diff spans for a modified pair `(left_line, right_line)`.
    pub fn inline_diff_for_pair(
        &mut self,
        left: &TextBuffer,
        right: &TextBuffer,
        left_line: u32,
        right_line: u32,
    ) -> &InlineDiffSpans {
        self.inline_cache
            .entry((left_line, right_line))
            .or_insert_with(|| {
                let l = left.line_text_stripped(left_line as usize);
                let r = right.line_text_stripped(right_line as usize);
                compute_inline_diff(&l, &r)
            })
    }
}

/// Line threshold above which `Auto` / `Histogram` falls back to `Myers` to avoid
/// `imara-diff` Histogram's O(H*N) worst case on high-hunk unique-line inputs (Spike B finding).
pub const HISTOGRAM_AUTO_FALLBACK_TOTAL_LINES: usize = 200_000;

/// Compute line-level diff with `imara-diff` (Histogram default) and filler-row alignment.
/// Returns `None` if cancelled via `cancel`.
pub fn compute_line_diff(
    left: &TextBuffer,
    right: &TextBuffer,
    algorithm: DiffAlgorithmChoice,
    ignore_rules: &CompiledIgnoreRules,
    cancel: Option<&AtomicBool>,
) -> Option<DiffResult> {
    if is_cancelled(cancel) {
        return None;
    }

    let left_count = left.line_count();
    let right_count = right.line_count();
    let effective_algo = if algorithm == DiffAlgorithmChoice::Histogram
        && (left_count + right_count) > HISTOGRAM_AUTO_FALLBACK_TOTAL_LINES
    {
        Algorithm::Myers
    } else {
        algorithm.into()
    };

    let mut input: InternedInput<String> = InternedInput::default();
    let noop = ignore_rules.is_noop();
    let only_eol = ignore_rules.is_only_eol_ignored();

    input.before.reserve(left_count);
    for i in 0..left_count {
        if i & 0x3FFF == 0 && is_cancelled(cancel) {
            return None;
        }
        let token = if only_eol {
            input.interner.intern(left.line_text_stripped(i))
        } else if noop {
            input.interner.intern(left.line_raw(i))
        } else {
            let raw = left.line_raw(i);
            let norm = ignore_rules.normalize_line(&raw);
            input.interner.intern(norm.into_owned())
        };
        input.before.push(token);
    }

    input.after.reserve(right_count);
    for i in 0..right_count {
        if i & 0x3FFF == 0 && is_cancelled(cancel) {
            return None;
        }
        let token = if only_eol {
            input.interner.intern(right.line_text_stripped(i))
        } else if noop {
            input.interner.intern(right.line_raw(i))
        } else {
            let raw = right.line_raw(i);
            let norm = ignore_rules.normalize_line(&raw);
            input.interner.intern(norm.into_owned())
        };
        input.after.push(token);
    }

    if is_cancelled(cancel) {
        return None;
    }

    let diff = Diff::compute(effective_algo, &input);
    if is_cancelled(cancel) {
        return None;
    }

    let mut hunks = Vec::new();
    let mut prev_left: u32 = 0;
    let mut unified_cursor: u32 = 0;
    let mut added_lines: u32 = 0;
    let mut deleted_lines: u32 = 0;
    let mut modified_lines: u32 = 0;

    for h in diff.hunks() {
        let l_start = h.before.start;
        let l_count = h.before.end - h.before.start;
        let r_start = h.after.start;
        let r_count = h.after.end - h.after.start;

        let equal_gap = l_start - prev_left;
        unified_cursor += equal_gap;

        let u_count = l_count.max(r_count);
        let kind = if l_count == 0 {
            added_lines += r_count;
            HunkKind::Added
        } else if r_count == 0 {
            deleted_lines += l_count;
            HunkKind::Deleted
        } else {
            modified_lines += u_count;
            HunkKind::Modified
        };

        hunks.push(DiffHunk {
            left_start: l_start,
            left_count: l_count,
            right_start: r_start,
            right_count: r_count,
            unified_start: unified_cursor,
            unified_count: u_count,
            kind: kind as u32,
            _reserved: 0,
        });

        unified_cursor += u_count;
        prev_left = h.before.end;
    }

    let trailing_equal = (left_count as u32).saturating_sub(prev_left);
    let total_unified_rows = unified_cursor + trailing_equal;

    Some(DiffResult {
        hunks,
        total_unified_rows,
        left_line_count: left_count as u32,
        right_line_count: right_count as u32,
        added_lines,
        deleted_lines,
        modified_lines,
        inline_cache: HashMap::new(),
    })
}

#[inline]
fn line_for_diff(buf: &TextBuffer, idx: usize, ignore_rules: &CompiledIgnoreRules) -> String {
    if ignore_rules.is_only_eol_ignored() {
        buf.line_text_stripped(idx)
    } else if ignore_rules.is_noop() {
        buf.line_raw(idx)
    } else {
        let raw = buf.line_raw(idx);
        ignore_rules.normalize_line(&raw).into_owned()
    }
}

/// Compute line-level diff honoring user-defined manual Synchronization Links.
/// Each anchor `(left_line, right_line)` partitions the two buffers and forces the two lines
/// onto the exact same unified row (as Equal if normalized contents match, else a 1x1 Modified hunk).
pub fn compute_line_diff_with_sync_links(
    left: &TextBuffer,
    right: &TextBuffer,
    algorithm: DiffAlgorithmChoice,
    ignore_rules: &CompiledIgnoreRules,
    sync_links: &[SyncLink],
    cancel: Option<&AtomicBool>,
) -> Option<DiffResult> {
    if sync_links.is_empty() {
        return compute_line_diff(left, right, algorithm, ignore_rules, cancel);
    }
    if is_cancelled(cancel) {
        return None;
    }

    let left_count = left.line_count() as u32;
    let right_count = right.line_count() as u32;

    // Sanitize anchors into strictly monotonic in-bounds pairs.
    let mut valid_links: Vec<SyncLink> = Vec::with_capacity(sync_links.len());
    for &link in sync_links {
        if link.left_line >= left_count || link.right_line >= right_count {
            continue;
        }
        if let Some(prev) = valid_links.last() {
            if link.left_line <= prev.left_line || link.right_line <= prev.right_line {
                continue;
            }
        }
        valid_links.push(link);
    }

    if valid_links.is_empty() {
        return compute_line_diff(left, right, algorithm, ignore_rules, cancel);
    }

    let effective_algo: Algorithm = if algorithm == DiffAlgorithmChoice::Histogram
        && (left_count as usize + right_count as usize) > HISTOGRAM_AUTO_FALLBACK_TOTAL_LINES
    {
        Algorithm::Myers
    } else {
        algorithm.into()
    };

    let mut hunks: Vec<DiffHunk> = Vec::new();
    let mut unified_cursor: u32 = 0;
    let mut added_lines: u32 = 0;
    let mut deleted_lines: u32 = 0;
    let mut modified_lines: u32 = 0;

    let diff_segment = |l_start: u32,
                            l_end: u32,
                            r_start: u32,
                            r_end: u32,
                            hunks: &mut Vec<DiffHunk>,
                            unified_cursor: &mut u32,
                            added_lines: &mut u32,
                            deleted_lines: &mut u32,
                            modified_lines: &mut u32|
     -> bool {
        if is_cancelled(cancel) {
            return false;
        }
        let l_len = l_end.saturating_sub(l_start);
        let r_len = r_end.saturating_sub(r_start);
        if l_len == 0 && r_len == 0 {
            return true;
        }
        if l_len == 0 {
            *added_lines += r_len;
            hunks.push(DiffHunk {
                left_start: l_start,
                left_count: 0,
                right_start: r_start,
                right_count: r_len,
                unified_start: *unified_cursor,
                unified_count: r_len,
                kind: HunkKind::Added as u32,
                _reserved: 0,
            });
            *unified_cursor += r_len;
            return true;
        }
        if r_len == 0 {
            *deleted_lines += l_len;
            hunks.push(DiffHunk {
                left_start: l_start,
                left_count: l_len,
                right_start: r_start,
                right_count: 0,
                unified_start: *unified_cursor,
                unified_count: l_len,
                kind: HunkKind::Deleted as u32,
                _reserved: 0,
            });
            *unified_cursor += l_len;
            return true;
        }

        let mut input: InternedInput<String> = InternedInput::default();
        input.before.reserve(l_len as usize);
        for i in l_start..l_end {
            let tok = input.interner.intern(line_for_diff(left, i as usize, ignore_rules));
            input.before.push(tok);
        }
        input.after.reserve(r_len as usize);
        for i in r_start..r_end {
            let tok = input.interner.intern(line_for_diff(right, i as usize, ignore_rules));
            input.after.push(tok);
        }

        if is_cancelled(cancel) {
            return false;
        }
        let diff = Diff::compute(effective_algo, &input);
        let mut prev_l: u32 = 0;

        for h in diff.hunks() {
            let hl_start = h.before.start;
            let hl_count = h.before.end - h.before.start;
            let hr_start = h.after.start;
            let hr_count = h.after.end - h.after.start;

            let equal_gap = hl_start - prev_l;
            *unified_cursor += equal_gap;

            let u_count = hl_count.max(hr_count);
            let kind = if hl_count == 0 {
                *added_lines += hr_count;
                HunkKind::Added
            } else if hr_count == 0 {
                *deleted_lines += hl_count;
                HunkKind::Deleted
            } else {
                *modified_lines += u_count;
                HunkKind::Modified
            };

            hunks.push(DiffHunk {
                left_start: l_start + hl_start,
                left_count: hl_count,
                right_start: r_start + hr_start,
                right_count: hr_count,
                unified_start: *unified_cursor,
                unified_count: u_count,
                kind: kind as u32,
                _reserved: 0,
            });

            *unified_cursor += u_count;
            prev_l = h.before.end;
        }

        let trailing = l_len.saturating_sub(prev_l);
        *unified_cursor += trailing;
        true
    };

    let mut cur_l: u32 = 0;
    let mut cur_r: u32 = 0;

    for anchor in &valid_links {
        if !diff_segment(
            cur_l,
            anchor.left_line,
            cur_r,
            anchor.right_line,
            &mut hunks,
            &mut unified_cursor,
            &mut added_lines,
            &mut deleted_lines,
            &mut modified_lines,
        ) {
            return None;
        }

        // Emit the anchored line pair on the exact same unified row.
        let l_norm = line_for_diff(left, anchor.left_line as usize, ignore_rules);
        let r_norm = line_for_diff(right, anchor.right_line as usize, ignore_rules);
        if l_norm != r_norm {
            modified_lines += 1;
            hunks.push(DiffHunk {
                left_start: anchor.left_line,
                left_count: 1,
                right_start: anchor.right_line,
                right_count: 1,
                unified_start: unified_cursor,
                unified_count: 1,
                kind: HunkKind::Modified as u32,
                _reserved: 0,
            });
        }
        unified_cursor += 1;
        cur_l = anchor.left_line + 1;
        cur_r = anchor.right_line + 1;
    }

    if !diff_segment(
        cur_l,
        left_count,
        cur_r,
        right_count,
        &mut hunks,
        &mut unified_cursor,
        &mut added_lines,
        &mut deleted_lines,
        &mut modified_lines,
    ) {
        return None;
    }

    Some(DiffResult {
        hunks,
        total_unified_rows: unified_cursor,
        left_line_count: left_count,
        right_line_count: right_count,
        added_lines,
        deleted_lines,
        modified_lines,
        inline_cache: HashMap::new(),
    })
}

/// Secondary word/char inline diff using `similar` with 4,000-byte single-line circuit breaker.
pub fn compute_inline_diff(left: &str, right: &str) -> InlineDiffSpans {
    if left.len() > INLINE_DIFF_MAX_LINE_BYTES || right.len() > INLINE_DIFF_MAX_LINE_BYTES {
        return InlineDiffSpans {
            left_spans: Vec::new(),
            right_spans: Vec::new(),
            circuit_broken: true,
        };
    }

    let mut left_spans = Vec::new();
    let mut right_spans = Vec::new();

    // Word-level diff first for readability on longer code lines, char-level on short lines.
    let diff = if left.len() + right.len() <= 240 {
        TextDiff::from_chars(left, right)
    } else {
        TextDiff::from_words(left, right)
    };

    let mut l_byte: u32 = 0;
    let mut r_byte: u32 = 0;

    for change in diff.iter_all_changes() {
        let len = change.value().len() as u32;
        match change.tag() {
            ChangeTag::Equal => {
                l_byte += len;
                r_byte += len;
            }
            ChangeTag::Delete => {
                push_merged_span(&mut left_spans, l_byte, len);
                l_byte += len;
            }
            ChangeTag::Insert => {
                push_merged_span(&mut right_spans, r_byte, len);
                r_byte += len;
            }
        }
    }

    InlineDiffSpans {
        left_spans,
        right_spans,
        circuit_broken: false,
    }
}

#[inline]
fn push_merged_span(spans: &mut Vec<ByteSpan>, start: u32, len: u32) {
    if len == 0 {
        return;
    }
    if let Some(last) = spans.last_mut() {
        if last.start + last.len == start {
            last.len += len;
            return;
        }
    }
    spans.push(ByteSpan { start, len });
}

#[inline]
fn is_cancelled(cancel: Option<&AtomicBool>) -> bool {
    cancel.is_some_and(|c| c.load(Ordering::Relaxed))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ignore::IgnoreOptions;

    #[test]
    fn maps_filler_rows_and_hunks_accurately() {
        let left = TextBuffer::from_str("a\nb\nc\nd\n");
        let right = TextBuffer::from_str("a\nB\nc\ne\nf\nd\n");
        let rules = CompiledIgnoreRules::new(IgnoreOptions::default()).unwrap();
        let res = compute_line_diff(&left, &right, DiffAlgorithmChoice::Histogram, &rules, None)
            .unwrap();

        assert_eq!(res.hunks.len(), 2);
        assert_eq!(res.total_unified_rows, 6);

        // Row 0: Equal (0, 0)
        let r0 = res.map_unified_row(0).unwrap();
        assert_eq!((r0.left_line, r0.right_line, r0.left_kind), (Some(0), Some(0), RowKind::Equal));
        // Row 1: Modified (1, 1)
        let r1 = res.map_unified_row(1).unwrap();
        assert_eq!((r1.left_line, r1.right_line, r1.left_kind), (Some(1), Some(1), RowKind::Modified));
        // Row 3 & 4: Added on right (left filler)
        let r3 = res.map_unified_row(3).unwrap();
        assert_eq!((r3.left_line, r3.right_line, r3.left_kind, r3.right_kind), (None, Some(3), RowKind::Filler, RowKind::Added));
        // Row 5: Trailing Equal (3, 5)
        let r5 = res.map_unified_row(5).unwrap();
        assert_eq!((r5.left_line, r5.right_line, r5.left_kind), (Some(3), Some(5), RowKind::Equal));
    }

    #[test]
    fn inline_diff_circuit_breaks_long_json_line() {
        let long_left = "a".repeat(INLINE_DIFF_MAX_LINE_BYTES + 100);
        let long_right = "b".repeat(INLINE_DIFF_MAX_LINE_BYTES + 100);
        let spans = compute_inline_diff(&long_left, &long_right);
        assert!(spans.circuit_broken);
        assert!(spans.left_spans.is_empty());
    }

    #[test]
    fn ignores_crlf_vs_lf_by_default_and_detects_when_strict() {
        let mut left_str = String::new();
        let mut right_str = String::new();
        for i in 0..320 {
            left_str.push_str(&format!("line {i} value=ok\r\n"));
            if i == 150 {
                right_str.push_str(&format!("line {i} value=CHANGED\n"));
            } else {
                right_str.push_str(&format!("line {i} value=ok\n"));
            }
        }
        let left = TextBuffer::from_str(&left_str);
        let right = TextBuffer::from_str(&right_str);

        // Default rules ignore CRLF vs LF -> only the 1 truly changed line is a hunk!
        let default_rules = CompiledIgnoreRules::new(IgnoreOptions::default()).unwrap();
        let res = compute_line_diff(&left, &right, DiffAlgorithmChoice::Histogram, &default_rules, None)
            .unwrap();
        assert_eq!(res.hunks.len(), 1);
        assert_eq!(res.modified_lines, 1);
        assert_eq!(res.hunks[0].left_start, 150);

        // Strict EOL mode (user explicitly unchecks ignore_line_endings) detects all 320 lines
        let strict_rules = CompiledIgnoreRules::new(IgnoreOptions {
            ignore_line_endings: false,
            ..Default::default()
        })
        .unwrap();
        let strict_res = compute_line_diff(&left, &right, DiffAlgorithmChoice::Histogram, &strict_rules, None)
            .unwrap();
        assert_eq!(strict_res.modified_lines, 320);
    }

    #[test]
    fn manual_sync_links_anchor_lines_and_preserve_row_mapping_invariants() {
        let left = TextBuffer::from_str("header\nalpha\nbeta\ngamma\nfooter\n");
        let right = TextBuffer::from_str("header\nx1\nx2\ngamma_renamed\nfooter\n");
        let rules = CompiledIgnoreRules::new(IgnoreOptions::default()).unwrap();

        // Pin left line 3 ("gamma") to right line 3 ("gamma_renamed")
        let links = vec![SyncLink {
            left_line: 3,
            right_line: 3,
        }];
        let res = compute_line_diff_with_sync_links(
            &left,
            &right,
            DiffAlgorithmChoice::Histogram,
            &rules,
            &links,
            None,
        )
        .unwrap();

        // Find the unified row containing left_line=3 and confirm right_line=3 sits on the exact same row
        let mut found_anchor = false;
        for u in 0..res.total_unified_rows {
            let m = res.map_unified_row(u).unwrap();
            if m.left_line == Some(3) {
                assert_eq!(m.right_line, Some(3));
                assert_eq!(m.left_kind, RowKind::Modified);
                assert_eq!(m.right_kind, RowKind::Modified);
                found_anchor = true;
            }
            if m.left_line == Some(4) {
                assert_eq!(m.right_line, Some(4));
                assert_eq!(m.left_kind, RowKind::Equal);
            }
        }
        assert!(found_anchor);
    }
}
