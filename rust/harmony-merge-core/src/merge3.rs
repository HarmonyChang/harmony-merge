use std::path::{Path, PathBuf};
use std::sync::RwLock;

use imara_diff::{Algorithm, Diff, InternedInput};

use crate::buffer::TextBuffer;
use crate::diff_engine::{DiffAlgorithmChoice, HISTOGRAM_AUTO_FALLBACK_TOTAL_LINES};
use crate::io_safe::{atomic_save_buffer, BackupMode};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum Merge3BlockKind {
    Equal = 0,
    LeftOnly = 1,
    RightOnly = 2,
    BothSame = 3,
    Conflict = 4,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum Merge3Resolution {
    Unresolved = 0,
    UseLeft = 1,
    UseRight = 2,
    UseBase = 3,
    UseBothLeftFirst = 4,
    UseBothRightFirst = 5,
    Custom = 6,
}

#[derive(Debug, Clone)]
pub struct Merge3Block {
    pub base_start: u32,
    pub base_count: u32,
    pub left_start: u32,
    pub left_count: u32,
    pub right_start: u32,
    pub right_count: u32,
    pub unified_start: u32,
    pub unified_count: u32,
    pub out_start: u32,
    pub out_count: u32,
    pub kind: Merge3BlockKind,
    pub resolution: Merge3Resolution,
    pub custom_lines: Option<Vec<String>>,
}

impl Merge3Block {
    #[inline]
    pub fn unified_end(&self) -> u32 {
        self.unified_start + self.unified_count
    }

    #[inline]
    pub fn is_unresolved_conflict(&self) -> bool {
        self.kind == Merge3BlockKind::Conflict && self.resolution == Merge3Resolution::Unresolved
    }
}

#[derive(Debug, Clone)]
pub struct Merge3Summary {
    pub total_unified_rows: u32,
    pub total_output_lines: u32,
    pub block_count: u32,
    pub conflict_count: u32,
    pub unresolved_conflict_count: u32,
    pub auto_merged_count: u32,
    pub is_dirty: bool,
    pub saved_cleanly: bool,
    pub can_undo: bool,
    pub can_redo: bool,
}

#[derive(Debug, Clone)]
pub struct Merge3ViewportRow {
    pub unified_row: u32,
    pub block_index: u32,
    pub block_kind: Merge3BlockKind,
    pub resolution: Merge3Resolution,
    pub left_line: Option<u32>,
    pub base_line: Option<u32>,
    pub right_line: Option<u32>,
    pub left_text: String,
    pub base_text: String,
    pub right_text: String,
    pub left_is_filler: bool,
    pub base_is_filler: bool,
    pub right_is_filler: bool,
}

#[derive(Debug, Clone)]
pub struct Merge3OutputLine {
    pub line_index: u32,
    pub block_index: u32,
    pub block_kind: Merge3BlockKind,
    pub resolution: Merge3Resolution,
    pub text: String,
}

#[derive(Debug, Clone)]
struct ResolutionSnapshot {
    entries: Vec<(usize, Merge3Resolution, Option<Vec<String>>)>,
}

struct Merge3State {
    base: TextBuffer,
    left: TextBuffer,
    right: TextBuffer,
    base_path: Option<PathBuf>,
    left_path: Option<PathBuf>,
    right_path: Option<PathBuf>,
    output_path: Option<PathBuf>,
    line_ending: String,
    blocks: Vec<Merge3Block>,
    output_lines: Vec<String>,
    output_block_owners: Vec<u32>,
    total_unified_rows: u32,
    is_dirty: bool,
    saved_cleanly: bool,
    undo_stack: Vec<ResolutionSnapshot>,
    redo_stack: Vec<ResolutionSnapshot>,
}

/// Thread-safe Rust three-way merge session (`BASE`, `LOCAL/Ours`, `REMOTE/Theirs` -> `MERGED`).
pub struct ThreeWayMergeSession {
    state: RwLock<Merge3State>,
}

#[derive(Debug, Clone, Copy)]
struct TwoWayChange {
    base_start: u32,
    base_end: u32,
    side_end: u32,
}

fn compute_two_way_changes(
    base: &TextBuffer,
    side: &TextBuffer,
    algorithm: DiffAlgorithmChoice,
) -> Vec<TwoWayChange> {
    let b_count = base.line_count();
    let s_count = side.line_count();
    let effective_algo: Algorithm = if algorithm == DiffAlgorithmChoice::Histogram
        && (b_count + s_count) > HISTOGRAM_AUTO_FALLBACK_TOTAL_LINES
    {
        Algorithm::Myers
    } else {
        algorithm.into()
    };

    let mut input: InternedInput<String> = InternedInput::default();
    input.before.reserve(b_count);
    for i in 0..b_count {
        let tok = input.interner.intern(base.line_text_stripped(i));
        input.before.push(tok);
    }
    input.after.reserve(s_count);
    for i in 0..s_count {
        let tok = input.interner.intern(side.line_text_stripped(i));
        input.after.push(tok);
    }

    let diff = Diff::compute(effective_algo, &input);
    diff.hunks()
        .map(|h| TwoWayChange {
            base_start: h.before.start,
            base_end: h.before.end,
            side_end: h.after.end,
        })
        .collect()
}

#[inline]
fn intervals_overlap_or_coincide(a_start: u32, a_end: u32, b_start: u32, b_end: u32) -> bool {
    if a_start == a_end && b_start == b_end {
        a_start == b_start
    } else if a_start == a_end {
        a_start >= b_start && a_start <= b_end
    } else if b_start == b_end {
        b_start >= a_start && b_start <= a_end
    } else {
        a_start < b_end && b_start < a_end
    }
}

fn lines_equal(left: &TextBuffer, l_start: u32, l_end: u32, right: &TextBuffer, r_start: u32, r_end: u32) -> bool {
    let l_len = l_end.saturating_sub(l_start);
    let r_len = r_end.saturating_sub(r_start);
    if l_len != r_len {
        return false;
    }
    for i in 0..l_len {
        if left.line_text_stripped((l_start + i) as usize)
            != right.line_text_stripped((r_start + i) as usize)
        {
            return false;
        }
    }
    true
}

/// Core 3-way merge algorithm combining `diff(base, left)` and `diff(base, right)`.
pub fn compute_three_way_blocks(
    base: &TextBuffer,
    left: &TextBuffer,
    right: &TextBuffer,
    algorithm: DiffAlgorithmChoice,
) -> (Vec<Merge3Block>, u32) {
    let base_len = base.line_count() as u32;
    let left_len = left.line_count() as u32;
    let right_len = right.line_count() as u32;

    let l_changes = compute_two_way_changes(base, left, algorithm);
    let r_changes = compute_two_way_changes(base, right, algorithm);

    let mut blocks: Vec<Merge3Block> = Vec::new();
    let mut b_cur: u32 = 0;
    let mut l_cur: u32 = 0;
    let mut r_cur: u32 = 0;
    let mut u_cur: u32 = 0;

    let mut li: usize = 0;
    let mut ri: usize = 0;

    let push_equal = |b_from: u32,
                      b_to: u32,
                      l_cur: &mut u32,
                      r_cur: &mut u32,
                      u_cur: &mut u32,
                      blocks: &mut Vec<Merge3Block>| {
        let len = b_to.saturating_sub(b_from);
        if len == 0 {
            return;
        }
        blocks.push(Merge3Block {
            base_start: b_from,
            base_count: len,
            left_start: *l_cur,
            left_count: len,
            right_start: *r_cur,
            right_count: len,
            unified_start: *u_cur,
            unified_count: len,
            out_start: 0,
            out_count: 0,
            kind: Merge3BlockKind::Equal,
            resolution: Merge3Resolution::UseBase,
            custom_lines: None,
        });
        *l_cur += len;
        *r_cur += len;
        *u_cur += len;
    };

    while li < l_changes.len() || ri < r_changes.len() {
        let next_b = match (l_changes.get(li), r_changes.get(ri)) {
            (Some(lc), Some(rc)) => lc.base_start.min(rc.base_start),
            (Some(lc), None) => lc.base_start,
            (None, Some(rc)) => rc.base_start,
            (None, None) => break,
        };

        if next_b > b_cur {
            push_equal(b_cur, next_b, &mut l_cur, &mut r_cur, &mut u_cur, &mut blocks);
            b_cur = next_b;
        }

        // Start a cluster covering overlapping changes on base from either/both sides.
        let mut cluster_b_start = b_cur;
        let mut cluster_b_end = b_cur;
        let mut has_left = false;
        let mut has_right = false;

        // Seed cluster with earliest change.
        if let Some(lc) = l_changes.get(li) {
            if let Some(rc) = r_changes.get(ri) {
                if lc.base_start <= rc.base_start {
                    cluster_b_start = lc.base_start;
                    cluster_b_end = lc.base_end;
                    has_left = true;
                    li += 1;
                } else {
                    cluster_b_start = rc.base_start;
                    cluster_b_end = rc.base_end;
                    has_right = true;
                    ri += 1;
                }
            } else {
                cluster_b_start = lc.base_start;
                cluster_b_end = lc.base_end;
                has_left = true;
                li += 1;
            }
        } else if let Some(rc) = r_changes.get(ri) {
            cluster_b_start = rc.base_start;
            cluster_b_end = rc.base_end;
            has_right = true;
            ri += 1;
        }

        // Expand cluster until neither side overlaps [cluster_b_start, cluster_b_end].
        let mut l_end_target = if has_left {
            l_changes[li - 1].side_end
        } else {
            l_cur + (cluster_b_end - cluster_b_start)
        };
        let mut r_end_target = if has_right {
            r_changes[ri - 1].side_end
        } else {
            r_cur + (cluster_b_end - cluster_b_start)
        };

        loop {
            let mut grew = false;
            if let Some(lc) = l_changes.get(li) {
                if intervals_overlap_or_coincide(
                    cluster_b_start,
                    cluster_b_end,
                    lc.base_start,
                    lc.base_end,
                ) {
                    cluster_b_end = cluster_b_end.max(lc.base_end);
                    has_left = true;
                    l_end_target = lc.side_end;
                    li += 1;
                    grew = true;
                }
            }
            if let Some(rc) = r_changes.get(ri) {
                if intervals_overlap_or_coincide(
                    cluster_b_start,
                    cluster_b_end,
                    rc.base_start,
                    rc.base_end,
                ) {
                    cluster_b_end = cluster_b_end.max(rc.base_end);
                    has_right = true;
                    r_end_target = rc.side_end;
                    ri += 1;
                    grew = true;
                }
            }
            if !grew {
                break;
            }
        }

        // Compute exact side ends aligned to `cluster_b_end`.
        // If a side's last included change ended before `cluster_b_end`, add the remaining base delta.
        let l_end = if has_left {
            let last_lc = l_changes[li - 1];
            l_end_target + cluster_b_end.saturating_sub(last_lc.base_end)
        } else {
            l_cur + cluster_b_end.saturating_sub(cluster_b_start)
        }
        .min(left_len);

        let r_end = if has_right {
            let last_rc = r_changes[ri - 1];
            r_end_target + cluster_b_end.saturating_sub(last_rc.base_end)
        } else {
            r_cur + cluster_b_end.saturating_sub(cluster_b_start)
        }
        .min(right_len);

        let b_cnt = cluster_b_end.saturating_sub(cluster_b_start);
        let l_cnt = l_end.saturating_sub(l_cur);
        let r_cnt = r_end.saturating_sub(r_cur);
        let u_cnt = b_cnt.max(l_cnt).max(r_cnt).max(1);

        let (kind, resolution) = match (has_left, has_right) {
            (true, false) => (Merge3BlockKind::LeftOnly, Merge3Resolution::UseLeft),
            (false, true) => (Merge3BlockKind::RightOnly, Merge3Resolution::UseRight),
            (true, true) => {
                if lines_equal(left, l_cur, l_end, right, r_cur, r_end) {
                    (Merge3BlockKind::BothSame, Merge3Resolution::UseLeft)
                } else {
                    (Merge3BlockKind::Conflict, Merge3Resolution::Unresolved)
                }
            }
            (false, false) => (Merge3BlockKind::Equal, Merge3Resolution::UseBase),
        };

        blocks.push(Merge3Block {
            base_start: cluster_b_start,
            base_count: b_cnt,
            left_start: l_cur,
            left_count: l_cnt,
            right_start: r_cur,
            right_count: r_cnt,
            unified_start: u_cur,
            unified_count: u_cnt,
            out_start: 0,
            out_count: 0,
            kind,
            resolution,
            custom_lines: None,
        });

        b_cur = cluster_b_end;
        l_cur = l_end;
        r_cur = r_end;
        u_cur += u_cnt;
    }

    // Trailing equal lines
    if b_cur < base_len {
        let rem = base_len - b_cur;
        let l_rem = left_len.saturating_sub(l_cur).min(rem);
        let r_rem = right_len.saturating_sub(r_cur).min(rem);
        let eq_len = rem.min(l_rem).min(r_rem);
        if eq_len > 0 {
            push_equal(
                b_cur,
                b_cur + eq_len,
                &mut l_cur,
                &mut r_cur,
                &mut u_cur,
                &mut blocks,
            );
        }
    }

    (blocks, u_cur)
}

fn collect_buffer_slice(buf: &TextBuffer, start: u32, count: u32) -> Vec<String> {
    let mut out = Vec::with_capacity(count as usize);
    for i in start..(start + count) {
        if (i as usize) < buf.line_count() {
            out.push(buf.line_text_stripped(i as usize));
        }
    }
    out
}

fn block_synthesized_lines(
    block: &Merge3Block,
    base: &TextBuffer,
    left: &TextBuffer,
    right: &TextBuffer,
) -> Vec<String> {
    match block.resolution {
        Merge3Resolution::UseBase => collect_buffer_slice(base, block.base_start, block.base_count),
        Merge3Resolution::UseLeft => collect_buffer_slice(left, block.left_start, block.left_count),
        Merge3Resolution::UseRight => collect_buffer_slice(right, block.right_start, block.right_count),
        Merge3Resolution::UseBothLeftFirst => {
            let mut v = collect_buffer_slice(left, block.left_start, block.left_count);
            v.extend(collect_buffer_slice(right, block.right_start, block.right_count));
            v
        }
        Merge3Resolution::UseBothRightFirst => {
            let mut v = collect_buffer_slice(right, block.right_start, block.right_count);
            v.extend(collect_buffer_slice(left, block.left_start, block.left_count));
            v
        }
        Merge3Resolution::Custom => block.custom_lines.clone().unwrap_or_default(),
        Merge3Resolution::Unresolved => {
            let mut v = Vec::new();
            v.push("<<<<<<< 左侧 (Ours)".to_string());
            v.extend(collect_buffer_slice(left, block.left_start, block.left_count));
            v.push("=======".to_string());
            v.extend(collect_buffer_slice(right, block.right_start, block.right_count));
            v.push(">>>>>>> 右侧 (Theirs)".to_string());
            v
        }
    }
}

fn rebuild_output_locked(s: &mut Merge3State) {
    s.output_lines.clear();
    s.output_block_owners.clear();

    for idx in 0..s.blocks.len() {
        let out_start = s.output_lines.len() as u32;
        let lines = block_synthesized_lines(&s.blocks[idx], &s.base, &s.left, &s.right);
        let out_count = lines.len() as u32;
        s.blocks[idx].out_start = out_start;
        s.blocks[idx].out_count = out_count;
        for line in lines {
            s.output_lines.push(line);
            s.output_block_owners.push(idx as u32);
        }
    }
}

impl ThreeWayMergeSession {
    pub fn from_buffers(
        base: TextBuffer,
        left: TextBuffer,
        right: TextBuffer,
        base_path: Option<PathBuf>,
        left_path: Option<PathBuf>,
        right_path: Option<PathBuf>,
        output_path: Option<PathBuf>,
    ) -> Self {
        let line_ending = match left.line_ending {
            crate::encoding::LineEnding::Crlf => "\r\n".to_string(),
            crate::encoding::LineEnding::Cr => "\r".to_string(),
            _ => "\n".to_string(),
        };
        let (blocks, total_unified_rows) =
            compute_three_way_blocks(&base, &left, &right, DiffAlgorithmChoice::Histogram);

        let mut state = Merge3State {
            base,
            left,
            right,
            base_path,
            left_path,
            right_path,
            output_path,
            line_ending,
            blocks,
            output_lines: Vec::new(),
            output_block_owners: Vec::new(),
            total_unified_rows,
            is_dirty: true,
            saved_cleanly: false,
            undo_stack: Vec::new(),
            redo_stack: Vec::new(),
        };
        rebuild_output_locked(&mut state);
        Self {
            state: RwLock::new(state),
        }
    }

    pub fn from_files(
        base_path: &Path,
        left_path: &Path,
        right_path: &Path,
        output_path: Option<&Path>,
    ) -> std::io::Result<Self> {
        let base = TextBuffer::from_file(base_path)?;
        let left = TextBuffer::from_file(left_path)?;
        let right = TextBuffer::from_file(right_path)?;
        Ok(Self::from_buffers(
            base,
            left,
            right,
            Some(base_path.to_path_buf()),
            Some(left_path.to_path_buf()),
            Some(right_path.to_path_buf()),
            output_path.map(|p| p.to_path_buf()),
        ))
    }

    pub fn from_strings(
        base: &str,
        left: &str,
        right: &str,
        output_path: Option<PathBuf>,
    ) -> Self {
        Self::from_buffers(
            TextBuffer::from_str(base),
            TextBuffer::from_str(left),
            TextBuffer::from_str(right),
            None,
            None,
            None,
            output_path,
        )
    }

    pub fn summary(&self) -> Merge3Summary {
        let s = self.state.read().unwrap();
        let mut conflict_count: u32 = 0;
        let mut unresolved_conflict_count: u32 = 0;
        let mut auto_merged_count: u32 = 0;
        for b in &s.blocks {
            match b.kind {
                Merge3BlockKind::Conflict => {
                    conflict_count += 1;
                    if b.resolution == Merge3Resolution::Unresolved {
                        unresolved_conflict_count += 1;
                    }
                }
                Merge3BlockKind::LeftOnly
                | Merge3BlockKind::RightOnly
                | Merge3BlockKind::BothSame => {
                    auto_merged_count += 1;
                }
                Merge3BlockKind::Equal => {}
            }
        }
        Merge3Summary {
            total_unified_rows: s.total_unified_rows,
            total_output_lines: s.output_lines.len() as u32,
            block_count: s.blocks.len() as u32,
            conflict_count,
            unresolved_conflict_count,
            auto_merged_count,
            is_dirty: s.is_dirty,
            saved_cleanly: s.saved_cleanly,
            can_undo: !s.undo_stack.is_empty(),
            can_redo: !s.redo_stack.is_empty(),
        }
    }

    pub fn blocks(&self) -> Vec<Merge3Block> {
        self.state.read().unwrap().blocks.clone()
    }

    pub fn paths(&self) -> (Option<String>, Option<String>, Option<String>, Option<String>) {
        let s = self.state.read().unwrap();
        (
            s.base_path.as_ref().map(|p| p.to_string_lossy().into_owned()),
            s.left_path.as_ref().map(|p| p.to_string_lossy().into_owned()),
            s.right_path.as_ref().map(|p| p.to_string_lossy().into_owned()),
            s.output_path.as_ref().map(|p| p.to_string_lossy().into_owned()),
        )
    }

    pub fn viewport_rows(&self, start_row: u32, end_row: u32) -> Vec<Merge3ViewportRow> {
        let s = self.state.read().unwrap();
        let clamped_end = end_row.min(s.total_unified_rows);
        if start_row >= clamped_end {
            return Vec::new();
        }
        let mut rows = Vec::with_capacity((clamped_end - start_row) as usize);

        for row in start_row..clamped_end {
            let b_idx = s.blocks.partition_point(|b| b.unified_end() <= row);
            if b_idx >= s.blocks.len() {
                break;
            }
            let b = &s.blocks[b_idx];
            let offset = row.saturating_sub(b.unified_start);

            let left_line = if offset < b.left_count {
                Some(b.left_start + offset)
            } else {
                None
            };
            let base_line = if offset < b.base_count {
                Some(b.base_start + offset)
            } else {
                None
            };
            let right_line = if offset < b.right_count {
                Some(b.right_start + offset)
            } else {
                None
            };

            let left_text = left_line
                .map(|ln| s.left.line_text_stripped(ln as usize))
                .unwrap_or_default();
            let base_text = base_line
                .map(|ln| s.base.line_text_stripped(ln as usize))
                .unwrap_or_default();
            let right_text = right_line
                .map(|ln| s.right.line_text_stripped(ln as usize))
                .unwrap_or_default();

            rows.push(Merge3ViewportRow {
                unified_row: row,
                block_index: b_idx as u32,
                block_kind: b.kind,
                resolution: b.resolution,
                left_line,
                base_line,
                right_line,
                left_text,
                base_text,
                right_text,
                left_is_filler: left_line.is_none(),
                base_is_filler: base_line.is_none(),
                right_is_filler: right_line.is_none(),
            });
        }
        rows
    }

    pub fn output_lines_range(&self, start_line: u32, end_line: u32) -> Vec<Merge3OutputLine> {
        let s = self.state.read().unwrap();
        let total = s.output_lines.len() as u32;
        let clamped_end = end_line.min(total);
        if start_line >= clamped_end {
            return Vec::new();
        }
        let mut out = Vec::with_capacity((clamped_end - start_line) as usize);
        for ln in start_line..clamped_end {
            let b_idx = s.output_block_owners[ln as usize];
            let b = &s.blocks[b_idx as usize];
            out.push(Merge3OutputLine {
                line_index: ln,
                block_index: b_idx,
                block_kind: b.kind,
                resolution: b.resolution,
                text: s.output_lines[ln as usize].clone(),
            });
        }
        out
    }

    pub fn full_output_text(&self) -> String {
        let s = self.state.read().unwrap();
        if s.output_lines.is_empty() {
            return String::new();
        }
        let mut out = s.output_lines.join(&s.line_ending);
        out.push_str(&s.line_ending);
        out
    }

    pub fn resolve_block(&self, block_index: usize, resolution: Merge3Resolution) -> bool {
        let mut s = self.state.write().unwrap();
        if block_index >= s.blocks.len() {
            return false;
        }
        let prev = (
            block_index,
            s.blocks[block_index].resolution,
            s.blocks[block_index].custom_lines.clone(),
        );
        s.undo_stack.push(ResolutionSnapshot {
            entries: vec![prev],
        });
        s.redo_stack.clear();

        s.blocks[block_index].resolution = resolution;
        if resolution != Merge3Resolution::Custom {
            s.blocks[block_index].custom_lines = None;
        }
        rebuild_output_locked(&mut s);
        s.is_dirty = true;
        s.saved_cleanly = false;
        true
    }

    pub fn resolve_all_unresolved_conflicts(&self, resolution: Merge3Resolution) -> u32 {
        let mut s = self.state.write().unwrap();
        let mut prev_entries = Vec::new();
        for (idx, b) in s.blocks.iter().enumerate() {
            if b.is_unresolved_conflict() {
                prev_entries.push((idx, b.resolution, b.custom_lines.clone()));
            }
        }
        if prev_entries.is_empty() {
            return 0;
        }
        let count = prev_entries.len() as u32;
        s.undo_stack.push(ResolutionSnapshot {
            entries: prev_entries,
        });
        s.redo_stack.clear();

        for b in &mut s.blocks {
            if b.is_unresolved_conflict() {
                b.resolution = resolution;
                b.custom_lines = None;
            }
        }
        rebuild_output_locked(&mut s);
        s.is_dirty = true;
        s.saved_cleanly = false;
        count
    }

    pub fn set_block_custom_text(&self, block_index: usize, text: &str) -> bool {
        let mut s = self.state.write().unwrap();
        if block_index >= s.blocks.len() {
            return false;
        }
        let prev = (
            block_index,
            s.blocks[block_index].resolution,
            s.blocks[block_index].custom_lines.clone(),
        );
        s.undo_stack.push(ResolutionSnapshot {
            entries: vec![prev],
        });
        s.redo_stack.clear();

        let lines: Vec<String> = if text.is_empty() {
            Vec::new()
        } else {
            text.split('\n')
                .map(|l| l.trim_end_matches('\r').to_string())
                .collect()
        };
        s.blocks[block_index].resolution = Merge3Resolution::Custom;
        s.blocks[block_index].custom_lines = Some(lines);
        rebuild_output_locked(&mut s);
        s.is_dirty = true;
        s.saved_cleanly = false;
        true
    }

    /// Directly edit a single line inside the bottom Merged Output pane while keeping block sync intact.
    pub fn edit_output_line(&self, output_line: usize, new_line_text: &str) -> bool {
        let mut s = self.state.write().unwrap();
        if output_line >= s.output_lines.len() {
            return false;
        }
        let b_idx = s.output_block_owners[output_line] as usize;
        let b_out_start = s.blocks[b_idx].out_start as usize;
        let b_out_count = s.blocks[b_idx].out_count as usize;
        let rel = output_line.saturating_sub(b_out_start);

        let mut updated: Vec<String> = s.output_lines[b_out_start..(b_out_start + b_out_count)].to_vec();
        if rel < updated.len() {
            updated[rel] = new_line_text.to_string();
        }

        let prev = (
            b_idx,
            s.blocks[b_idx].resolution,
            s.blocks[b_idx].custom_lines.clone(),
        );
        s.undo_stack.push(ResolutionSnapshot {
            entries: vec![prev],
        });
        s.redo_stack.clear();

        s.blocks[b_idx].resolution = Merge3Resolution::Custom;
        s.blocks[b_idx].custom_lines = Some(updated);
        rebuild_output_locked(&mut s);
        s.is_dirty = true;
        s.saved_cleanly = false;
        true
    }

    pub fn undo(&self) -> bool {
        let mut s = self.state.write().unwrap();
        let Some(snap) = s.undo_stack.pop() else {
            return false;
        };
        let mut redo_entries = Vec::with_capacity(snap.entries.len());
        for (idx, prev_res, prev_custom) in snap.entries {
            if idx < s.blocks.len() {
                redo_entries.push((
                    idx,
                    s.blocks[idx].resolution,
                    s.blocks[idx].custom_lines.clone(),
                ));
                s.blocks[idx].resolution = prev_res;
                s.blocks[idx].custom_lines = prev_custom;
            }
        }
        s.redo_stack.push(ResolutionSnapshot {
            entries: redo_entries,
        });
        rebuild_output_locked(&mut s);
        s.is_dirty = true;
        s.saved_cleanly = false;
        true
    }

    pub fn redo(&self) -> bool {
        let mut s = self.state.write().unwrap();
        let Some(snap) = s.redo_stack.pop() else {
            return false;
        };
        let mut undo_entries = Vec::with_capacity(snap.entries.len());
        for (idx, next_res, next_custom) in snap.entries {
            if idx < s.blocks.len() {
                undo_entries.push((
                    idx,
                    s.blocks[idx].resolution,
                    s.blocks[idx].custom_lines.clone(),
                ));
                s.blocks[idx].resolution = next_res;
                s.blocks[idx].custom_lines = next_custom;
            }
        }
        s.undo_stack.push(ResolutionSnapshot {
            entries: undo_entries,
        });
        rebuild_output_locked(&mut s);
        s.is_dirty = true;
        s.saved_cleanly = false;
        true
    }

    pub fn save_output(
        &self,
        override_path: Option<&Path>,
        backup_mode: BackupMode,
        allow_unresolved: bool,
    ) -> Result<String, String> {
        let mut s = self.state.write().unwrap();
        let unresolved = s
            .blocks
            .iter()
            .filter(|b| b.is_unresolved_conflict())
            .count();
        if unresolved > 0 && !allow_unresolved {
            return Err(format!("UNRESOLVED_CONFLICTS:{unresolved}"));
        }

        let target = override_path
            .map(|p| p.to_path_buf())
            .or_else(|| s.output_path.clone())
            .ok_or_else(|| "尚未指定合并输出文件路径，请先使用「另存为」选择保存位置。".to_string())?;

        let content = if s.output_lines.is_empty() {
            String::new()
        } else {
            let mut out = s.output_lines.join(&s.line_ending);
            out.push_str(&s.line_ending);
            out
        };

        let mut buf = TextBuffer::from_str(&content);
        buf.encoding_name = s.left.encoding_name.clone();
        buf.has_bom = s.left.has_bom;
        buf.line_ending = s.left.line_ending;

        atomic_save_buffer(&buf, &target, backup_mode).map_err(|e| e.to_string())?;
        s.output_path = Some(target.clone());
        s.is_dirty = false;
        s.saved_cleanly = unresolved == 0;
        Ok(target.to_string_lossy().into_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn three_way_auto_merges_clean_edits_and_detects_real_conflict() {
        let base = "line1\nline2\nctxA\nline3\nctxB\nline4\nctxC\nline5\n";
        let left = "line1\nline2-LEFT\nctxA\nline3\nctxB\nline4-BOTH\nctxC\nline5-OURS\n";
        let right = "line1\nline2\nctxA\nline3-RIGHT\nctxB\nline4-BOTH\nctxC\nline5-THEIRS\n";

        let sess = ThreeWayMergeSession::from_strings(base, left, right, None);
        let sum = sess.summary();

        assert_eq!(sum.conflict_count, 1);
        assert_eq!(sum.unresolved_conflict_count, 1);
        assert_eq!(sum.auto_merged_count, 3); // LeftOnly + RightOnly + BothSame

        let blocks = sess.blocks();
        let conflict_idx = blocks
            .iter()
            .position(|b| b.kind == Merge3BlockKind::Conflict)
            .unwrap();

        // Before resolution, output contains conflict markers
        let before = sess.full_output_text();
        assert!(before.contains("<<<<<<<"));
        assert!(before.contains("line2-LEFT"));
        assert!(before.contains("line3-RIGHT"));
        assert!(before.contains("line4-BOTH"));

        // Resolve conflict using BothLeftFirst
        assert!(sess.resolve_block(conflict_idx, Merge3Resolution::UseBothLeftFirst));
        let sum2 = sess.summary();
        assert_eq!(sum2.unresolved_conflict_count, 0);
        assert!(sum2.can_undo);

        let after = sess.full_output_text();
        assert_eq!(
            after,
            "line1\nline2-LEFT\nctxA\nline3-RIGHT\nctxB\nline4-BOTH\nctxC\nline5-OURS\nline5-THEIRS\n"
        );

        // Undo brings conflict back to unresolved; redo resolves again
        assert!(sess.undo());
        assert_eq!(sess.summary().unresolved_conflict_count, 1);
        assert!(sess.redo());
        assert_eq!(sess.summary().unresolved_conflict_count, 0);
    }

    #[test]
    fn three_way_direct_output_line_edit_updates_owning_block_and_supports_undo() {
        let sess = ThreeWayMergeSession::from_strings(
            "header\nval = 1\nfooter\n",
            "header\nval = 2\nfooter\n",
            "header\nval = 3\nfooter\n",
            None,
        );
        let conflict_idx = sess
            .blocks()
            .iter()
            .position(|b| b.kind == Merge3BlockKind::Conflict)
            .unwrap();
        assert!(sess.set_block_custom_text(conflict_idx, "val = 2 + 3"));
        assert_eq!(sess.summary().unresolved_conflict_count, 0);
        assert_eq!(sess.full_output_text(), "header\nval = 2 + 3\nfooter\n");

        assert!(sess.edit_output_line(1, "val = 5"));
        assert_eq!(sess.full_output_text(), "header\nval = 5\nfooter\n");
        assert!(sess.undo());
        assert_eq!(sess.full_output_text(), "header\nval = 2 + 3\nfooter\n");
    }

    #[test]
    fn three_way_blocks_save_with_unresolved_conflicts_until_forced_or_resolved() {
        let dir = std::env::temp_dir().join(format!(
            "hm-merge3-test-{}",
            std::process::id()
        ));
        let _ = std::fs::create_dir_all(&dir);
        let out_file = dir.join("merged.txt");

        let sess = ThreeWayMergeSession::from_strings(
            "a\nconflict\nc\n",
            "a\nleft_val\nc\n",
            "a\nright_val\nc\n",
            Some(out_file.clone()),
        );

        // Must refuse safe save when unresolved conflicts remain
        let err = sess
            .save_output(None, BackupMode::None, false)
            .unwrap_err();
        assert_eq!(err, "UNRESOLVED_CONFLICTS:1");
        assert!(!sess.summary().saved_cleanly);

        // Resolve via UseRight and save atomically
        assert_eq!(
            sess.resolve_all_unresolved_conflicts(Merge3Resolution::UseRight),
            1
        );
        let saved = sess.save_output(None, BackupMode::None, false).unwrap();
        assert_eq!(saved, out_file.to_string_lossy());
        assert!(sess.summary().saved_cleanly);
        assert!(!sess.summary().is_dirty);

        let disk = std::fs::read_to_string(&out_file).unwrap();
        assert_eq!(disk, "a\nright_val\nc\n");

        let _ = std::fs::remove_dir_all(&dir);
    }
}
