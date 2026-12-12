use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, RwLock};

use crate::buffer::TextBuffer;
use crate::diff_engine::{
    compute_line_diff, compute_line_diff_with_sync_links, ByteSpan, DiffAlgorithmChoice, DiffHunk,
    DiffResult, RowKind, SyncLink,
};
use crate::highlight::{HighlightSpan, SyntaxHighlighter, SyntaxLanguage};
use crate::ignore::{CompiledIgnoreRules, IgnoreOptions};
use crate::io_safe::{
    atomic_save_buffer, check_external_change, snapshot_file_meta, BackupMode, ExternalChangeInfo,
    FileSnapshotMeta,
};
use crate::search::{search_buffer, SearchMatch, SearchOptions};
use crate::undo::{UndoEntry, UndoStack};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum PaneSide {
    Left = 0,
    Right = 1,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum MergeDirection {
    LeftToRight = 0,
    RightToLeft = 1,
}

impl MergeDirection {
    pub fn target_side(self) -> PaneSide {
        match self {
            MergeDirection::LeftToRight => PaneSide::Right,
            MergeDirection::RightToLeft => PaneSide::Left,
        }
    }
}

/// Target-side perspective summary for Level-2 / Level-3 Merge All confirmation Sheet (SPEC 2.2).
#[derive(Debug, Clone, Default)]
pub struct MergeAllPreview {
    pub hunk_count: u32,
    pub added_lines: u32,
    pub modified_lines: u32,
    pub deleted_lines: u32,
    pub added_ranges: String,
    pub modified_ranges: String,
    pub deleted_ranges: String,
    pub target_dirty: bool,
    pub target_external_changed: bool,
    pub target_disk_mtime_secs: u64,
}

#[derive(Debug, Clone)]
pub struct VisibleRowData {
    pub unified_row: u32,
    pub left_line: Option<u32>,
    pub right_line: Option<u32>,
    pub left_kind: RowKind,
    pub right_kind: RowKind,
    pub hunk_index: Option<u32>,
    pub left_text: String,
    pub right_text: String,
    pub left_inline_spans: Vec<ByteSpan>,
    pub right_inline_spans: Vec<ByteSpan>,
    pub left_syntax_spans: Vec<HighlightSpan>,
    pub right_syntax_spans: Vec<HighlightSpan>,
    pub inline_circuit_broken: bool,
}

#[derive(Debug, Clone)]
pub struct SideMetaInfo {
    pub path: Option<String>,
    pub encoding_name: String,
    pub line_ending: String,
    pub is_binary: bool,
    pub is_dirty: bool,
    pub is_read_only: bool,
    pub language: SyntaxLanguage,
}

struct SessionState {
    left: TextBuffer,
    right: TextBuffer,
    left_meta: Option<FileSnapshotMeta>,
    right_meta: Option<FileSnapshotMeta>,
    left_dirty: bool,
    right_dirty: bool,
    left_read_only: bool,
    right_read_only: bool,
    diff: DiffResult,
    left_hl: SyntaxHighlighter,
    right_hl: SyntaxHighlighter,
    algorithm: DiffAlgorithmChoice,
    ignore_rules: CompiledIgnoreRules,
    sync_links: Vec<SyncLink>,
    undo: UndoStack,
    committed_generation: u64,
}

fn recompute_diff_locked(s: &mut SessionState) {
    let lc = s.left.line_count() as u32;
    let rc = s.right.line_count() as u32;
    s.sync_links
        .retain(|link| link.left_line < lc && link.right_line < rc);
    s.diff = compute_line_diff_with_sync_links(
        &s.left,
        &s.right,
        s.algorithm,
        &s.ignore_rules,
        &s.sync_links,
        None,
    )
    .unwrap_or_else(DiffResult::empty);
}

/// Thread-safe diff session holding the single Rust Rope source of truth, collaborative undo stack,
/// merge actions, search/replace, safe atomic save, and background cancellation state.
pub struct DiffSession {
    state: RwLock<SessionState>,
    latest_generation: AtomicU64,
    active_cancel: RwLock<Arc<AtomicBool>>,
}

impl DiffSession {
    pub fn from_buffers(
        left: TextBuffer,
        right: TextBuffer,
        language: SyntaxLanguage,
        algorithm: DiffAlgorithmChoice,
        ignore_options: IgnoreOptions,
    ) -> Result<Self, regex::Error> {
        let ignore_rules = CompiledIgnoreRules::new(ignore_options)?;
        let diff = compute_line_diff(&left, &right, algorithm, &ignore_rules, None)
            .unwrap_or_else(DiffResult::empty);

        let mut left_hl = SyntaxHighlighter::new(language);
        let mut right_hl = SyntaxHighlighter::new(language);
        left_hl.reparse_full(left.rope());
        right_hl.reparse_full(right.rope());

        Ok(Self {
            state: RwLock::new(SessionState {
                left,
                right,
                left_meta: None,
                right_meta: None,
                left_dirty: false,
                right_dirty: false,
                left_read_only: false,
                right_read_only: false,
                diff,
                left_hl,
                right_hl,
                algorithm,
                ignore_rules,
                sync_links: Vec::new(),
                undo: UndoStack::new(256),
                committed_generation: 1,
            }),
            latest_generation: AtomicU64::new(1),
            active_cancel: RwLock::new(Arc::new(AtomicBool::new(false))),
        })
    }

    pub fn from_strings(left: &str, right: &str, language: SyntaxLanguage) -> Self {
        Self::from_buffers(
            TextBuffer::from_str(left),
            TextBuffer::from_str(right),
            language,
            DiffAlgorithmChoice::Histogram,
            IgnoreOptions::default(),
        )
        .expect("default ignore options always compile")
    }

    pub fn from_files(
        left_path: impl AsRef<Path>,
        right_path: impl AsRef<Path>,
        language: SyntaxLanguage,
    ) -> std::io::Result<Self> {
        let left_snap = snapshot_file_meta(&left_path)?;
        let right_snap = snapshot_file_meta(&right_path)?;
        let left = TextBuffer::from_file(&left_path)?;
        let right = TextBuffer::from_file(&right_path)?;
        let lang = if language == SyntaxLanguage::PlainText {
            detect_language_from_path(left_path.as_ref())
                .or_else(|| detect_language_from_path(right_path.as_ref()))
                .unwrap_or(SyntaxLanguage::PlainText)
        } else {
            language
        };

        let sess = Self::from_buffers(
            left,
            right,
            lang,
            DiffAlgorithmChoice::Histogram,
            IgnoreOptions::default(),
        )
        .expect("default ignore options always compile");

        {
            let mut s = sess.state.write().unwrap();
            s.left_meta = Some(left_snap);
            s.right_meta = Some(right_snap);
        }
        Ok(sess)
    }

    pub fn generation(&self) -> u64 {
        self.latest_generation.load(Ordering::SeqCst)
    }

    pub fn committed_generation(&self) -> u64 {
        self.state.read().unwrap().committed_generation
    }

    pub fn total_unified_rows(&self) -> u32 {
        self.state.read().unwrap().diff.total_unified_rows
    }

    pub fn hunk_count(&self) -> usize {
        self.state.read().unwrap().diff.hunks.len()
    }

    pub fn diff_summary(&self) -> (u32, u32, u32, u32, u32) {
        let s = self.state.read().unwrap();
        (
            s.diff.total_unified_rows,
            s.diff.hunks.len() as u32,
            s.diff.added_lines,
            s.diff.deleted_lines,
            s.diff.modified_lines,
        )
    }

    pub fn hunks_cloned(&self) -> Vec<DiffHunk> {
        self.state.read().unwrap().diff.hunks.clone()
    }

    pub fn with_hunks<R>(&self, f: impl FnOnce(&[DiffHunk]) -> R) -> R {
        let s = self.state.read().unwrap();
        f(&s.diff.hunks)
    }

    pub fn is_highlight_downgraded(&self) -> (bool, bool) {
        let s = self.state.read().unwrap();
        (s.left_hl.downgraded, s.right_hl.downgraded)
    }

    pub fn encoding_labels(&self) -> (String, String, String, String) {
        let s = self.state.read().unwrap();
        (
            s.left.encoding_name.clone(),
            s.left.line_ending.label().to_string(),
            s.right.encoding_name.clone(),
            s.right.line_ending.label().to_string(),
        )
    }

    pub fn side_meta(&self, side: PaneSide) -> SideMetaInfo {
        let s = self.state.read().unwrap();
        match side {
            PaneSide::Left => SideMetaInfo {
                path: s
                    .left_meta
                    .as_ref()
                    .map(|m| m.path.to_string_lossy().to_string()),
                encoding_name: s.left.encoding_name.clone(),
                line_ending: s.left.line_ending.label().to_string(),
                is_binary: s.left.is_binary,
                is_dirty: s.left_dirty,
                is_read_only: s.left_read_only,
                language: s.left_hl.language(),
            },
            PaneSide::Right => SideMetaInfo {
                path: s
                    .right_meta
                    .as_ref()
                    .map(|m| m.path.to_string_lossy().to_string()),
                encoding_name: s.right.encoding_name.clone(),
                line_ending: s.right.line_ending.label().to_string(),
                is_binary: s.right.is_binary,
                is_dirty: s.right_dirty,
                is_read_only: s.right_read_only,
                language: s.right_hl.language(),
            },
        }
    }

    pub fn full_text(&self, side: PaneSide) -> String {
        let s = self.state.read().unwrap();
        match side {
            PaneSide::Left => s.left.full_text(),
            PaneSide::Right => s.right.full_text(),
        }
    }

    pub fn set_read_only(&self, side: PaneSide, read_only: bool) {
        let mut s = self.state.write().unwrap();
        match side {
            PaneSide::Left => s.left_read_only = read_only,
            PaneSide::Right => s.right_read_only = read_only,
        }
    }

    pub fn set_language(&self, language: SyntaxLanguage) {
        let mut s = self.state.write().unwrap();
        s.left_hl = SyntaxHighlighter::new(language);
        s.right_hl = SyntaxHighlighter::new(language);
        let lr = s.left.rope().clone();
        let rr = s.right.rope().clone();
        s.left_hl.reparse_full(&lr);
        s.right_hl.reparse_full(&rr);
    }

    pub fn load_file_side(&self, side: PaneSide, path: impl AsRef<Path>) -> std::io::Result<()> {
        let snap = snapshot_file_meta(&path)?;
        let buf = TextBuffer::from_file(&path)?;
        let guessed_lang = detect_language_from_path(path.as_ref());

        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        match side {
            PaneSide::Left => {
                s.left = buf;
                s.left_meta = Some(snap);
                s.left_dirty = false;
            }
            PaneSide::Right => {
                s.right = buf;
                s.right_meta = Some(snap);
                s.right_dirty = false;
            }
        }
        if let Some(lang) = guessed_lang {
            s.left_hl = SyntaxHighlighter::new(lang);
            s.right_hl = SyntaxHighlighter::new(lang);
        }
        let lr = s.left.rope().clone();
        let rr = s.right.rope().clone();
        s.left_hl.reparse_full(&lr);
        s.right_hl.reparse_full(&rr);
        recompute_diff_locked(&mut s);
        s.undo.clear();
        s.committed_generation = new_gen;
        Ok(())
    }

    pub fn swap_sides(&self) {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut guard = self.state.write().unwrap();
        let s = &mut *guard;
        std::mem::swap(&mut s.left, &mut s.right);
        std::mem::swap(&mut s.left_meta, &mut s.right_meta);
        std::mem::swap(&mut s.left_dirty, &mut s.right_dirty);
        std::mem::swap(&mut s.left_read_only, &mut s.right_read_only);
        std::mem::swap(&mut s.left_hl, &mut s.right_hl);
        for link in &mut s.sync_links {
            std::mem::swap(&mut link.left_line, &mut link.right_line);
        }
        s.sync_links.sort();
        recompute_diff_locked(s);
        s.undo.clear();
        s.committed_generation = new_gen;
    }

    pub fn check_external_change_side(&self, side: PaneSide) -> ExternalChangeInfo {
        let s = self.state.read().unwrap();
        let meta = match side {
            PaneSide::Left => s.left_meta.as_ref(),
            PaneSide::Right => s.right_meta.as_ref(),
        };
        match meta {
            Some(m) => check_external_change(m),
            None => ExternalChangeInfo {
                changed: false,
                exists_on_disk: false,
                current_mtime_secs: 0,
                current_file_size: 0,
            },
        }
    }

    pub fn save_side(
        &self,
        side: PaneSide,
        override_path: Option<&Path>,
        backup_mode: BackupMode,
    ) -> std::io::Result<String> {
        let (target_path, buf_clone) = {
            let s = self.state.read().unwrap();
            let path = if let Some(p) = override_path {
                p.to_path_buf()
            } else {
                let meta = match side {
                    PaneSide::Left => s.left_meta.as_ref(),
                    PaneSide::Right => s.right_meta.as_ref(),
                };
                match meta {
                    Some(m) => m.path.clone(),
                    None => {
                        return Err(std::io::Error::new(
                            std::io::ErrorKind::InvalidInput,
                            "no target path for unsaved buffer",
                        ));
                    }
                }
            };
            let buf = match side {
                PaneSide::Left => s.left.clone(),
                PaneSide::Right => s.right.clone(),
            };
            (path, buf)
        };

        let new_meta = atomic_save_buffer(&buf_clone, &target_path, backup_mode)?;
        let saved_str = new_meta.path.to_string_lossy().to_string();

        let mut s = self.state.write().unwrap();
        match side {
            PaneSide::Left => {
                s.left_meta = Some(new_meta);
                s.left_dirty = false;
            }
            PaneSide::Right => {
                s.right_meta = Some(new_meta);
                s.right_dirty = false;
            }
        }
        Ok(saved_str)
    }

    pub fn read_disk_text_for_side(&self, side: PaneSide) -> std::io::Result<String> {
        let path: PathBuf = {
            let s = self.state.read().unwrap();
            let meta = match side {
                PaneSide::Left => s.left_meta.as_ref(),
                PaneSide::Right => s.right_meta.as_ref(),
            };
            meta.map(|m| m.path.clone()).ok_or_else(|| {
                std::io::Error::new(std::io::ErrorKind::NotFound, "no backing file on disk")
            })?
        };
        Ok(TextBuffer::from_file(path)?.full_text())
    }

    // MARK: - Bidirectional Merge (Hunk / Selected Unified Rows / Merge All)

    /// Merge a single diff hunk in `direction` strictly in target side's memory buffer.
    /// Returns `Ok(true)` if applied, `Ok(false)` if out of bounds or target is read-only.
    pub fn merge_hunk(&self, hunk_index: usize, direction: MergeDirection) -> bool {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        let target_side = direction.target_side();
        if (target_side == PaneSide::Left && s.left_read_only)
            || (target_side == PaneSide::Right && s.right_read_only)
        {
            return false;
        }
        let Some(&hunk) = s.diff.hunks.get(hunk_index) else {
            return false;
        };

        let (src_start, src_count, dst_start, dst_count) = match direction {
            MergeDirection::LeftToRight => (
                hunk.left_start as usize,
                hunk.left_count as usize,
                hunk.right_start as usize,
                hunk.right_count as usize,
            ),
            MergeDirection::RightToLeft => (
                hunk.right_start as usize,
                hunk.right_count as usize,
                hunk.left_start as usize,
                hunk.left_count as usize,
            ),
        };

        let label = match direction {
            MergeDirection::LeftToRight => "合并 1 个差异块到右侧".to_string(),
            MergeDirection::RightToLeft => "合并 1 个差异块到左侧".to_string(),
        };

        apply_line_block_replace(&mut s, direction, src_start, src_count, dst_start, dst_count, label);
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        true
    }

    /// Merge a specific range of unified rows `[start_row, end_row]` (inclusive) for line-level or
    /// selected-lines merge (SPEC 2.2).
    pub fn merge_unified_row_range(
        &self,
        start_unified_row: u32,
        end_unified_row: u32,
        direction: MergeDirection,
    ) -> bool {
        let lo = start_unified_row.min(end_unified_row);
        let hi = start_unified_row.max(end_unified_row);
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        let target_side = direction.target_side();
        if (target_side == PaneSide::Left && s.left_read_only)
            || (target_side == PaneSide::Right && s.right_read_only)
        {
            return false;
        }

        // Collect corresponding source/target line ranges covered by [lo..=hi]
        let mut src_min: Option<usize> = None;
        let mut src_max: Option<usize> = None;
        let mut dst_min: Option<usize> = None;
        let mut dst_max: Option<usize> = None;
        let mut dst_insert_at: Option<usize> = None;

        for u_row in lo..=hi {
            let Some(m) = s.diff.map_unified_row(u_row) else {
                continue;
            };
            let (src_line, dst_line) = match direction {
                MergeDirection::LeftToRight => (m.left_line, m.right_line),
                MergeDirection::RightToLeft => (m.right_line, m.left_line),
            };
            if let Some(sl) = src_line {
                let sl = sl as usize;
                src_min = Some(src_min.map_or(sl, |v| v.min(sl)));
                src_max = Some(src_max.map_or(sl, |v| v.max(sl)));
            }
            if let Some(dl) = dst_line {
                let dl = dl as usize;
                dst_min = Some(dst_min.map_or(dl, |v| v.min(dl)));
                dst_max = Some(dst_max.map_or(dl, |v| v.max(dl)));
            } else if dst_insert_at.is_none() {
                if let Some(h_idx) = m.hunk_index {
                    if let Some(h) = s.diff.hunks.get(h_idx as usize) {
                        dst_insert_at = Some(match direction {
                            MergeDirection::LeftToRight => h.right_start as usize,
                            MergeDirection::RightToLeft => h.left_start as usize,
                        });
                    }
                }
            }
        }

        let (src_start, src_count) = match (src_min, src_max) {
            (Some(a), Some(b)) => (a, b - a + 1),
            _ => (0, 0),
        };
        let (dst_start, dst_count) = match (dst_min, dst_max) {
            (Some(a), Some(b)) => (a, b - a + 1),
            _ => (dst_insert_at.unwrap_or(0), 0),
        };

        if src_count == 0 && dst_count == 0 {
            return false;
        }

        let label = match direction {
            MergeDirection::LeftToRight => "合并选中行到右侧".to_string(),
            MergeDirection::RightToLeft => "合并选中行到左侧".to_string(),
        };
        apply_line_block_replace(&mut s, direction, src_start, src_count, dst_start, dst_count, label);
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        true
    }

    /// Compute target-side perspective summary for Level-2 / Level-3 Merge All confirmation Sheet.
    pub fn preview_merge_all(&self, direction: MergeDirection) -> MergeAllPreview {
        let s = self.state.read().unwrap();
        let target_side = direction.target_side();
        let target_dirty = match target_side {
            PaneSide::Left => s.left_dirty,
            PaneSide::Right => s.right_dirty,
        };
        let ext_info = match target_side {
            PaneSide::Left => s.left_meta.as_ref().map(check_external_change),
            PaneSide::Right => s.right_meta.as_ref().map(check_external_change),
        };

        let mut added_lines = 0u32;
        let mut modified_lines = 0u32;
        let mut deleted_lines = 0u32;
        let mut added_ranges: Vec<String> = Vec::new();
        let mut modified_ranges: Vec<String> = Vec::new();
        let mut deleted_ranges: Vec<String> = Vec::new();

        for h in &s.diff.hunks {
            let (src_c, dst_s, dst_c) = match direction {
                MergeDirection::LeftToRight => (h.left_count, h.right_start, h.right_count),
                MergeDirection::RightToLeft => (h.right_count, h.left_start, h.left_count),
            };

            if dst_c == 0 && src_c > 0 {
                // Inserting source lines into target -> target perspective: Added
                added_lines += src_c;
                added_ranges.push(format_1based_range(dst_s, src_c));
            } else if src_c == 0 && dst_c > 0 {
                // Deleting target-only lines -> target perspective: Deleted
                deleted_lines += dst_c;
                deleted_ranges.push(format_1based_range(dst_s, dst_c));
            } else {
                // Replacement hunk: min(src, dst) modified + any net add/delete
                let overlap = src_c.min(dst_c);
                if overlap > 0 {
                    modified_lines += overlap;
                    modified_ranges.push(format_1based_range(dst_s, overlap));
                }
                if src_c > dst_c {
                    let extra = src_c - dst_c;
                    added_lines += extra;
                    added_ranges.push(format_1based_range(dst_s + overlap, extra));
                } else if dst_c > src_c {
                    let extra = dst_c - src_c;
                    deleted_lines += extra;
                    deleted_ranges.push(format_1based_range(dst_s + overlap, extra));
                }
            }
        }

        MergeAllPreview {
            hunk_count: s.diff.hunks.len() as u32,
            added_lines,
            modified_lines,
            deleted_lines,
            added_ranges: join_ranges(&added_ranges),
            modified_ranges: join_ranges(&modified_ranges),
            deleted_ranges: join_ranges(&deleted_ranges),
            target_dirty,
            target_external_changed: ext_info.as_ref().is_some_and(|e| e.changed),
            target_disk_mtime_secs: ext_info.map_or(0, |e| e.current_mtime_secs),
        }
    }

    /// Apply all active diff hunks in `direction` strictly to target side's memory buffer (undoable).
    /// Respects active ignore rules: only non-ignored hunks are merged; ignored equal lines stay untouched.
    pub fn merge_all(&self, direction: MergeDirection) -> bool {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        let target_side = direction.target_side();
        if (target_side == PaneSide::Left && s.left_read_only)
            || (target_side == PaneSide::Right && s.right_read_only)
            || s.diff.hunks.is_empty()
        {
            return false;
        }

        let old_target_full = match target_side {
            PaneSide::Left => s.left.full_text(),
            PaneSide::Right => s.right.full_text(),
        };

        // Apply hunks from bottom to top so line indices never shift during batch application!
        let hunks_rev: Vec<DiffHunk> = s.diff.hunks.iter().copied().rev().collect();
        for h in hunks_rev {
            let (src_s, src_c, dst_s, dst_c) = match direction {
                MergeDirection::LeftToRight => (
                    h.left_start as usize,
                    h.left_count as usize,
                    h.right_start as usize,
                    h.right_count as usize,
                ),
                MergeDirection::RightToLeft => (
                    h.right_start as usize,
                    h.right_count as usize,
                    h.left_start as usize,
                    h.left_count as usize,
                ),
            };
            apply_line_block_replace_no_undo(&mut s, direction, src_s, src_c, dst_s, dst_c);
        }

        let new_target_full = match target_side {
            PaneSide::Left => s.left.full_text(),
            PaneSide::Right => s.right.full_text(),
        };

        let label = match direction {
            MergeDirection::LeftToRight => "全部合并到右侧".to_string(),
            MergeDirection::RightToLeft => "全部合并到左侧".to_string(),
        };
        s.undo.push(UndoEntry {
            side: target_side,
            start_byte: 0,
            old_text: old_target_full,
            new_text: new_target_full,
            label,
        });

        match target_side {
            PaneSide::Left => {
                s.left_dirty = true;
                let lr = s.left.rope().clone();
                s.left_hl.reparse_full(&lr);
            }
            PaneSide::Right => {
                s.right_dirty = true;
                let rr = s.right.rope().clone();
                s.right_hl.reparse_full(&rr);
            }
        }
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        true
    }

    // MARK: - Collaborative Undo / Redo

    pub fn undo(&self) -> Option<(PaneSide, String)> {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        let entry = s.undo.pop_undo()?;
        let side = entry.side;
        match side {
            PaneSide::Left => {
                let edit = s
                    .left
                    .apply_edit(entry.start_byte, entry.new_text.len(), &entry.old_text);
                s.left_hl.record_edit(edit);
                let lr = s.left.rope().clone();
                s.left_hl.reparse_full(&lr);
                s.left_dirty = true;
            }
            PaneSide::Right => {
                let edit = s
                    .right
                    .apply_edit(entry.start_byte, entry.new_text.len(), &entry.old_text);
                s.right_hl.record_edit(edit);
                let rr = s.right.rope().clone();
                s.right_hl.reparse_full(&rr);
                s.right_dirty = true;
            }
        }
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        Some((side, entry.label))
    }

    pub fn redo(&self) -> Option<(PaneSide, String)> {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        let entry = s.undo.pop_redo()?;
        let side = entry.side;
        match side {
            PaneSide::Left => {
                let edit = s
                    .left
                    .apply_edit(entry.start_byte, entry.old_text.len(), &entry.new_text);
                s.left_hl.record_edit(edit);
                let lr = s.left.rope().clone();
                s.left_hl.reparse_full(&lr);
                s.left_dirty = true;
            }
            PaneSide::Right => {
                let edit = s
                    .right
                    .apply_edit(entry.start_byte, entry.old_text.len(), &entry.new_text);
                s.right_hl.record_edit(edit);
                let rr = s.right.rope().clone();
                s.right_hl.reparse_full(&rr);
                s.right_dirty = true;
            }
        }
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        Some((side, entry.label))
    }

    pub fn can_undo_redo(&self) -> (bool, bool) {
        let s = self.state.read().unwrap();
        (s.undo.can_undo(), s.undo.can_redo())
    }

    // MARK: - Search & Replace

    pub fn search(
        &self,
        query: &str,
        options: SearchOptions,
        max_matches: usize,
    ) -> Result<Vec<SearchMatch>, regex::Error> {
        let s = self.state.read().unwrap();
        let mut matches = Vec::new();
        if options.search_left {
            search_buffer(
                &s.left,
                0,
                query,
                options.case_sensitive,
                options.use_regex,
                max_matches,
                &mut matches,
            )?;
        }
        if options.search_right && matches.len() < max_matches {
            search_buffer(
                &s.right,
                1,
                query,
                options.case_sensitive,
                options.use_regex,
                max_matches,
                &mut matches,
            )?;
        }
        Ok(matches)
    }

    /// Map a concrete `(side, line_idx)` back to its `unified_row` in O(log H) for search jump!
    pub fn unified_row_for_side_line(&self, side: PaneSide, line_idx: u32) -> u32 {
        let s = self.state.read().unwrap();
        let hunks = &s.diff.hunks;
        let idx = hunks.partition_point(|h| match side {
            PaneSide::Left => h.left_end() <= line_idx,
            PaneSide::Right => h.right_end() <= line_idx,
        });
        if let Some(h) = hunks.get(idx) {
            let (s_start, s_end) = match side {
                PaneSide::Left => (h.left_start, h.left_end()),
                PaneSide::Right => (h.right_start, h.right_end()),
            };
            if line_idx >= s_start && line_idx < s_end {
                return h.unified_start + (line_idx - s_start);
            }
        }
        if idx == 0 {
            line_idx
        } else {
            let prev = &hunks[idx - 1];
            let prev_side_end = match side {
                PaneSide::Left => prev.left_end(),
                PaneSide::Right => prev.right_end(),
            };
            prev.unified_end() + line_idx.saturating_sub(prev_side_end)
        }
    }

    pub fn replace_match(&self, m: SearchMatch, replacement: &str) -> bool {
        let side = if m.side == 0 {
            PaneSide::Left
        } else {
            PaneSide::Right
        };
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        if (side == PaneSide::Left && s.left_read_only)
            || (side == PaneSide::Right && s.right_read_only)
        {
            return false;
        }
        let (start_byte, old_text) = {
            let buf = match side {
                PaneSide::Left => &s.left,
                PaneSide::Right => &s.right,
            };
            let (line_start, _) = buf.line_byte_range_stripped(m.line_idx as usize);
            let sb = line_start + m.byte_start as usize;
            let old = buf.slice_bytes_to_string(sb, sb + m.byte_len as usize);
            (sb, old)
        };
        match side {
            PaneSide::Left => {
                let edit = s.left.apply_edit(start_byte, m.byte_len as usize, replacement);
                s.left_hl.record_edit(edit);
                let lr = s.left.rope().clone();
                s.left_hl.reparse_full(&lr);
                s.left_dirty = true;
            }
            PaneSide::Right => {
                let edit = s.right.apply_edit(start_byte, m.byte_len as usize, replacement);
                s.right_hl.record_edit(edit);
                let rr = s.right.rope().clone();
                s.right_hl.reparse_full(&rr);
                s.right_dirty = true;
            }
        }
        s.undo.push(UndoEntry {
            side,
            start_byte,
            old_text,
            new_text: replacement.to_string(),
            label: "替换匹配项".to_string(),
        });
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        true
    }

    pub fn replace_all(
        &self,
        query: &str,
        replacement: &str,
        options: SearchOptions,
    ) -> Result<u32, regex::Error> {
        let matches = self.search(query, options, 50_000)?;
        if matches.is_empty() {
            return Ok(0);
        }
        let mut count = 0u32;
        // Apply from bottom to top per side so byte offsets stay valid
        for m in matches.into_iter().rev() {
            if self.replace_match(m, replacement) {
                count += 1;
            }
        }
        Ok(count)
    }

    // MARK: - Incremental Edits & Background Recompute

    pub fn apply_incremental_edit(
        &self,
        side: PaneSide,
        start_byte: usize,
        deleted_bytes: usize,
        inserted_text: &str,
    ) -> u64 {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        {
            let mut active = self.active_cancel.write().unwrap();
            active.store(true, Ordering::SeqCst);
            *active = Arc::new(AtomicBool::new(false));
        }

        let mut s = self.state.write().unwrap();
        if (side == PaneSide::Left && s.left_read_only)
            || (side == PaneSide::Right && s.right_read_only)
        {
            return new_gen;
        }
        let old_text = match side {
            PaneSide::Left => s
                .left
                .slice_bytes_to_string(start_byte, start_byte.saturating_add(deleted_bytes)),
            PaneSide::Right => s
                .right
                .slice_bytes_to_string(start_byte, start_byte.saturating_add(deleted_bytes)),
        };
        match side {
            PaneSide::Left => {
                let edit = s.left.apply_edit(start_byte, deleted_bytes, inserted_text);
                s.left_hl.record_edit(edit);
                s.left_dirty = true;
            }
            PaneSide::Right => {
                let edit = s.right.apply_edit(start_byte, deleted_bytes, inserted_text);
                s.right_hl.record_edit(edit);
                s.right_dirty = true;
            }
        }
        s.undo.push(UndoEntry {
            side,
            start_byte,
            old_text,
            new_text: inserted_text.to_string(),
            label: if side == PaneSide::Left {
                "编辑左侧文本".to_string()
            } else {
                "编辑右侧文本".to_string()
            },
        });
        new_gen
    }

    pub fn apply_line_utf16_edit_fast(
        &self,
        side: PaneSide,
        line_idx: usize,
        utf16_start: usize,
        utf16_deleted_len: usize,
        inserted_text: &str,
    ) -> u64 {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        {
            let mut active = self.active_cancel.write().unwrap();
            active.store(true, Ordering::SeqCst);
            *active = Arc::new(AtomicBool::new(false));
        }

        let mut s = self.state.write().unwrap();
        if (side == PaneSide::Left && s.left_read_only)
            || (side == PaneSide::Right && s.right_read_only)
        {
            return new_gen;
        }

        let (start_byte, old_text) = {
            let buf = match side {
                PaneSide::Left => &s.left,
                PaneSide::Right => &s.right,
            };
            let total_lines = buf.line_count();
            if total_lines == 0 {
                (0, String::new())
            } else {
                let target_line = line_idx.min(total_lines - 1);
                let sb = buf.line_utf16_to_byte(target_line, utf16_start);
                let eb = buf.line_utf16_to_byte(target_line, utf16_start.saturating_add(utf16_deleted_len));
                (sb, buf.slice_bytes_to_string(sb, eb))
            }
        };

        match side {
            PaneSide::Left => {
                let edit = s.left.apply_edit(start_byte, old_text.len(), inserted_text);
                s.left_hl.record_edit(edit);
                s.left_dirty = true;
            }
            PaneSide::Right => {
                let edit = s.right.apply_edit(start_byte, old_text.len(), inserted_text);
                s.right_hl.record_edit(edit);
                s.right_dirty = true;
            }
        }
        s.undo.push(UndoEntry {
            side,
            start_byte,
            old_text,
            new_text: inserted_text.to_string(),
            label: if side == PaneSide::Left {
                "编辑左侧文本".to_string()
            } else {
                "编辑右侧文本".to_string()
            },
        });
        new_gen
    }

    /// Replace an arbitrary multi-line UTF-16 range `[start_line:start_u16 .. end_line:end_u16]`
    /// (passing `end_line == u32::MAX as usize` replaces through EOF, e.g. `⌘A` Select All + Paste/Delete).
    pub fn apply_range_utf16_edit_fast(
        &self,
        side: PaneSide,
        start_line: usize,
        start_u16: usize,
        end_line: usize,
        end_u16: usize,
        inserted_text: &str,
    ) -> u64 {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        {
            let mut active = self.active_cancel.write().unwrap();
            active.store(true, Ordering::SeqCst);
            *active = Arc::new(AtomicBool::new(false));
        }

        let mut s = self.state.write().unwrap();
        if (side == PaneSide::Left && s.left_read_only)
            || (side == PaneSide::Right && s.right_read_only)
        {
            return new_gen;
        }

        let (start_byte, old_text) = {
            let buf = match side {
                PaneSide::Left => &s.left,
                PaneSide::Right => &s.right,
            };
            if buf.line_count() == 0 {
                (0, String::new())
            } else {
                let sb = buf.line_utf16_to_byte(start_line, start_u16);
                let eb = if end_line >= buf.line_count() {
                    buf.len_bytes()
                } else {
                    buf.line_utf16_to_byte(end_line, end_u16)
                };
                let lo = sb.min(eb);
                let hi = sb.max(eb);
                (lo, buf.slice_bytes_to_string(lo, hi))
            }
        };

        match side {
            PaneSide::Left => {
                let edit = s.left.apply_edit(start_byte, old_text.len(), inserted_text);
                s.left_hl.record_edit(edit);
                s.left_dirty = true;
            }
            PaneSide::Right => {
                let edit = s.right.apply_edit(start_byte, old_text.len(), inserted_text);
                s.right_hl.record_edit(edit);
                s.right_dirty = true;
            }
        }
        s.undo.push(UndoEntry {
            side,
            start_byte,
            old_text,
            new_text: inserted_text.to_string(),
            label: if side == PaneSide::Left {
                "编辑左侧文本".to_string()
            } else {
                "编辑右侧文本".to_string()
            },
        });
        new_gen
    }

    pub fn apply_line_utf16_edit_and_recompute(
        &self,
        side: PaneSide,
        line_idx: usize,
        utf16_start: usize,
        utf16_deleted_len: usize,
        inserted_text: &str,
    ) -> u64 {
        let gen = self.apply_line_utf16_edit_fast(
            side,
            line_idx,
            utf16_start,
            utf16_deleted_len,
            inserted_text,
        );
        self.recompute_for_generation(gen);
        gen
    }

    pub fn recompute_for_generation(&self, target_gen: u64) -> bool {
        if self.latest_generation.load(Ordering::SeqCst) != target_gen {
            return false;
        }
        let cancel = self.active_cancel.read().unwrap().clone();
        let (
            left_snap,
            right_snap,
            algo,
            rules,
            links_snap,
            left_lang,
            right_lang,
            left_dirty,
            right_dirty,
            left_old_tree,
            right_old_tree,
        ) = {
            let s = self.state.read().unwrap();
            (
                s.left.clone(),
                s.right.clone(),
                s.algorithm,
                s.ignore_rules.clone(),
                s.sync_links.clone(),
                s.left_hl.language(),
                s.right_hl.language(),
                s.left_hl.dirty,
                s.right_hl.dirty,
                if s.left_hl.dirty {
                    s.left_hl.tree_snapshot()
                } else {
                    None
                },
                if s.right_hl.dirty {
                    s.right_hl.tree_snapshot()
                } else {
                    None
                },
            )
        };

        let Some(new_diff) = compute_line_diff_with_sync_links(
            &left_snap,
            &right_snap,
            algo,
            &rules,
            &links_snap,
            Some(cancel.as_ref()),
        ) else {
            return false;
        };

        let new_left_hl = if left_dirty {
            let Some(parsed) = SyntaxHighlighter::parse_snapshot_in_background(
                left_lang,
                left_snap.rope(),
                left_old_tree.as_ref(),
                Some(cancel.as_ref()),
            ) else {
                return false;
            };
            parsed
        } else {
            (None, false)
        };

        let new_right_hl = if right_dirty {
            let Some(parsed) = SyntaxHighlighter::parse_snapshot_in_background(
                right_lang,
                right_snap.rope(),
                right_old_tree.as_ref(),
                Some(cancel.as_ref()),
            ) else {
                return false;
            };
            parsed
        } else {
            (None, false)
        };

        let mut s = self.state.write().unwrap();
        if self.latest_generation.load(Ordering::SeqCst) != target_gen
            || cancel.load(Ordering::SeqCst)
        {
            return false;
        }
        s.diff = new_diff;
        if left_dirty {
            s.left_hl.replace_tree(new_left_hl.0, new_left_hl.1);
        }
        if right_dirty {
            s.right_hl.replace_tree(new_right_hl.0, new_right_hl.1);
        }
        s.committed_generation = target_gen;
        true
    }

    pub fn visible_rows(&self, start_row: u32, count: u32) -> Vec<VisibleRowData> {
        let mut s = self.state.write().unwrap();
        let total = s.diff.total_unified_rows;
        if start_row >= total || count == 0 {
            return Vec::new();
        }
        let end_row = start_row.saturating_add(count).min(total);
        let mut out = Vec::with_capacity((end_row - start_row) as usize);
        let mut left_hl_buf = Vec::new();
        let mut right_hl_buf = Vec::new();

        for row in start_row..end_row {
            let Some(m) = s.diff.map_unified_row(row) else {
                continue;
            };

            let left_text = m
                .left_line
                .map(|l| s.left.line_text_stripped(l as usize))
                .unwrap_or_default();
            let right_text = m
                .right_line
                .map(|r| s.right.line_text_stripped(r as usize))
                .unwrap_or_default();

            let (left_inline_spans, right_inline_spans, inline_circuit_broken) =
                if m.left_kind == RowKind::Modified && m.right_kind == RowKind::Modified {
                    if let (Some(l_idx), Some(r_idx)) = (m.left_line, m.right_line) {
                        let SessionState {
                            ref left,
                            ref right,
                            ref mut diff,
                            ..
                        } = *s;
                        let inline = diff.inline_diff_for_pair(left, right, l_idx, r_idx);
                        (
                            inline.left_spans.clone(),
                            inline.right_spans.clone(),
                            inline.circuit_broken,
                        )
                    } else {
                        (Vec::new(), Vec::new(), false)
                    }
                } else {
                    (Vec::new(), Vec::new(), false)
                };

            if let Some(l_idx) = m.left_line {
                let (bs, be) = s.left.line_byte_range_stripped(l_idx as usize);
                s.left_hl.highlight_line_range(bs, be, &mut left_hl_buf);
            } else {
                left_hl_buf.clear();
            }

            if let Some(r_idx) = m.right_line {
                let (bs, be) = s.right.line_byte_range_stripped(r_idx as usize);
                s.right_hl.highlight_line_range(bs, be, &mut right_hl_buf);
            } else {
                right_hl_buf.clear();
            }

            out.push(VisibleRowData {
                unified_row: m.unified_row,
                left_line: m.left_line,
                right_line: m.right_line,
                left_kind: m.left_kind,
                right_kind: m.right_kind,
                hunk_index: m.hunk_index,
                left_text,
                right_text,
                left_inline_spans,
                right_inline_spans,
                left_syntax_spans: left_hl_buf.clone(),
                right_syntax_spans: right_hl_buf.clone(),
                inline_circuit_broken,
            });
        }
        out
    }

    pub fn visible_hunk_slice(&self, start_row: u32, end_row: u32) -> (usize, usize) {
        self.state
            .read()
            .unwrap()
            .diff
            .visible_hunk_range(start_row, end_row)
    }

    pub fn set_ignore_options(&self, options: IgnoreOptions) -> Result<u64, regex::Error> {
        let compiled = CompiledIgnoreRules::new(options)?;
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        s.ignore_rules = compiled;
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        Ok(new_gen)
    }

    pub fn set_algorithm(&self, algorithm: DiffAlgorithmChoice) -> u64 {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        s.algorithm = algorithm;
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        new_gen
    }

    // MARK: - Phase 5: Manual Synchronization Links (手动对齐锚点)

    pub fn add_sync_link(&self, left_line: u32, right_line: u32) -> Result<u32, String> {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        let lc = s.left.line_count() as u32;
        let rc = s.right.line_count() as u32;
        if left_line >= lc || right_line >= rc {
            return Err("锚点行号超出文件范围".to_string());
        }

        let mut candidate: Vec<SyncLink> = s
            .sync_links
            .iter()
            .copied()
            .filter(|l| l.left_line != left_line && l.right_line != right_line)
            .collect();
        for existing in &candidate {
            let crosses = (left_line < existing.left_line && right_line > existing.right_line)
                || (left_line > existing.left_line && right_line < existing.right_line);
            if crosses {
                return Err(format!(
                    "对齐锚点 (L:{} ↔ R:{}) 与已有锚点 (L:{} ↔ R:{}) 交叉，请先移除冲突锚点",
                    left_line + 1,
                    right_line + 1,
                    existing.left_line + 1,
                    existing.right_line + 1
                ));
            }
        }
        candidate.push(SyncLink {
            left_line,
            right_line,
        });
        candidate.sort();
        s.sync_links = candidate;
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        Ok(s.sync_links.len() as u32)
    }

    pub fn remove_sync_link(&self, left_line: u32, right_line: u32) -> bool {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        let before = s.sync_links.len();
        s.sync_links.retain(|l| {
            if right_line == u32::MAX {
                l.left_line != left_line
            } else if left_line == u32::MAX {
                l.right_line != right_line
            } else {
                !(l.left_line == left_line && l.right_line == right_line)
            }
        });
        if s.sync_links.len() == before {
            return false;
        }
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        true
    }

    pub fn clear_sync_links(&self) -> bool {
        let new_gen = self.latest_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut s = self.state.write().unwrap();
        if s.sync_links.is_empty() {
            return false;
        }
        s.sync_links.clear();
        recompute_diff_locked(&mut s);
        s.committed_generation = new_gen;
        true
    }

    pub fn sync_links_with_unified_rows(&self) -> Vec<(u32, u32, u32)> {
        let s = self.state.read().unwrap();
        let mut out = Vec::with_capacity(s.sync_links.len());
        for link in &s.sync_links {
            let u_row = self.find_unified_row_locked(&s.diff, link.left_line);
            out.push((link.left_line, link.right_line, u_row));
        }
        out
    }

    fn find_unified_row_locked(&self, diff: &DiffResult, left_line: u32) -> u32 {
        let idx = diff
            .hunks
            .partition_point(|h| h.left_end() <= left_line);
        if idx < diff.hunks.len() {
            let h = &diff.hunks[idx];
            if left_line >= h.left_start && left_line < h.left_end() {
                return h.unified_start + (left_line - h.left_start);
            }
        }
        let (prev_u, prev_l) = if idx == 0 {
            (0, 0)
        } else {
            let prev = &diff.hunks[idx - 1];
            (prev.unified_end(), prev.left_end())
        };
        prev_u + left_line.saturating_sub(prev_l)
    }
}

fn apply_line_block_replace(
    s: &mut SessionState,
    direction: MergeDirection,
    src_start: usize,
    src_count: usize,
    dst_start: usize,
    dst_count: usize,
    label: String,
) {
    let target_side = direction.target_side();
    let (start_byte, old_text, new_text) =
        apply_line_block_replace_no_undo(s, direction, src_start, src_count, dst_start, dst_count);
    s.undo.push(UndoEntry {
        side: target_side,
        start_byte,
        old_text,
        new_text,
        label,
    });
    match target_side {
        PaneSide::Left => {
            s.left_dirty = true;
            let lr = s.left.rope().clone();
            s.left_hl.reparse_full(&lr);
        }
        PaneSide::Right => {
            s.right_dirty = true;
            let rr = s.right.rope().clone();
            s.right_hl.reparse_full(&rr);
        }
    }
}

/// Core safe line-block replacement handling EOF-without-newline edge cases cleanly.
fn apply_line_block_replace_no_undo(
    s: &mut SessionState,
    direction: MergeDirection,
    src_start: usize,
    src_count: usize,
    dst_start: usize,
    dst_count: usize,
) -> (usize, String, String) {
    let (src_text, dst_start_byte, dst_end_byte, dst_line_count, dst_ends_nl, dst_eol) =
        match direction {
            MergeDirection::LeftToRight => {
                let (ss, se) = s.left.line_range_bytes(src_start, src_count);
                let (ds, de) = s.right.line_range_bytes(dst_start, dst_count);
                (
                    s.left.slice_bytes_to_string(ss, se),
                    ds,
                    de,
                    s.right.line_count(),
                    s.right.ends_with_newline(),
                    s.right.default_eol_str(),
                )
            }
            MergeDirection::RightToLeft => {
                let (ss, se) = s.right.line_range_bytes(src_start, src_count);
                let (ds, de) = s.left.line_range_bytes(dst_start, dst_count);
                (
                    s.right.slice_bytes_to_string(ss, se),
                    ds,
                    de,
                    s.left.line_count(),
                    s.left.ends_with_newline(),
                    s.left.default_eol_str(),
                )
            }
        };

    let mut replacement = src_text;
    // Guard 1: Appending lines onto a target buffer that didn't end with a newline
    if dst_count == 0
        && dst_start >= dst_line_count
        && dst_line_count > 0
        && !dst_ends_nl
        && !replacement.is_empty()
    {
        replacement.insert_str(0, dst_eol);
    }
    // Guard 2: Inserting/replacing lines before an existing following line when source lacked trailing newline
    if dst_start + dst_count < dst_line_count
        && !replacement.is_empty()
        && !replacement.ends_with('\n')
        && !replacement.ends_with('\r')
    {
        replacement.push_str(dst_eol);
    }

    let old_text = match direction {
        MergeDirection::LeftToRight => {
            let old = s.right.slice_bytes_to_string(dst_start_byte, dst_end_byte);
            let edit = s
                .right
                .apply_edit(dst_start_byte, dst_end_byte - dst_start_byte, &replacement);
            s.right_hl.record_edit(edit);
            old
        }
        MergeDirection::RightToLeft => {
            let old = s.left.slice_bytes_to_string(dst_start_byte, dst_end_byte);
            let edit = s
                .left
                .apply_edit(dst_start_byte, dst_end_byte - dst_start_byte, &replacement);
            s.left_hl.record_edit(edit);
            old
        }
    };
    (dst_start_byte, old_text, replacement)
}

fn detect_language_from_path(path: &Path) -> Option<SyntaxLanguage> {
    let ext = path.extension()?.to_str()?;
    let lang = SyntaxLanguage::from_extension(ext);
    if lang == SyntaxLanguage::PlainText {
        None
    } else {
        Some(lang)
    }
}

fn format_1based_range(start_0based: u32, count: u32) -> String {
    let start = start_0based + 1;
    if count <= 1 {
        format!("{start}")
    } else {
        format!("{start}–{}", start + count - 1)
    }
}

fn join_ranges(ranges: &[String]) -> String {
    if ranges.is_empty() {
        return String::new();
    }
    let limit = 4;
    if ranges.len() <= limit {
        format!("第 {} 行", ranges.join("、"))
    } else {
        format!(
            "第 {} 等 {} 处",
            ranges[..limit].join("、"),
            ranges.len()
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;

    #[test]
    fn rapid_edits_never_let_stale_generation_overwrite_newer_result() {
        let mut left = String::new();
        let mut right = String::new();
        for i in 0..8_000 {
            left.push_str(&format!("public void method_{i}() {{ return {i}; }}\n"));
            right.push_str(&format!("public void method_{i}() {{ return {i}; }}\n"));
        }
        let session = Arc::new(DiffSession::from_strings(
            &left,
            &right,
            SyntaxLanguage::Java,
        ));

        let mut handles = Vec::new();
        let mut final_gen = 0;
        for step in 0..25 {
            let gen = session.apply_incremental_edit(
                PaneSide::Right,
                0,
                0,
                &format!("// edit {step}\n"),
            );
            final_gen = gen;
            let s = Arc::clone(&session);
            handles.push(thread::spawn(move || {
                s.recompute_for_generation(gen);
            }));
        }

        for h in handles {
            h.join().unwrap();
        }
        if session.committed_generation() != final_gen {
            assert!(session.recompute_for_generation(final_gen));
        }
        assert_eq!(session.committed_generation(), final_gen);
        assert!(session.hunk_count() >= 1);
    }

    #[test]
    fn merge_hunk_undo_redo_and_readonly_lock() {
        let left = "line 1\nline 2 old\nline 3\n";
        let right = "line 1\nline 2 new\nline 3\nline 4 added\n";
        let session = DiffSession::from_strings(left, right, SyntaxLanguage::PlainText);
        assert_eq!(session.hunk_count(), 2);

        // Lock right side -> merge left->right must be blocked
        session.set_read_only(PaneSide::Right, true);
        assert!(!session.merge_hunk(0, MergeDirection::LeftToRight));

        // Unlock and merge hunk 0 Left -> Right
        session.set_read_only(PaneSide::Right, false);
        assert!(session.merge_hunk(0, MergeDirection::LeftToRight));
        assert!(session.full_text(PaneSide::Right).contains("line 2 old"));
        assert_eq!(session.hunk_count(), 1);
        assert!(session.side_meta(PaneSide::Right).is_dirty);

        // Undo restores original right content
        let undone = session.undo().unwrap();
        assert_eq!(undone.0, PaneSide::Right);
        assert!(session.full_text(PaneSide::Right).contains("line 2 new"));
        assert_eq!(session.hunk_count(), 2);

        // Redo reapplies merge
        let redone = session.redo().unwrap();
        assert_eq!(redone.0, PaneSide::Right);
        assert!(session.full_text(PaneSide::Right).contains("line 2 old"));
        assert_eq!(session.hunk_count(), 1);
    }

    #[test]
    fn merge_all_preview_matches_target_perspective_and_handles_eof_without_newline() {
        let left = "a\nb_left\nc_left_only";
        let right = "a\nb_right\nd_right_1\nd_right_2";
        let session = DiffSession::from_strings(left, right, SyntaxLanguage::PlainText);

        let preview = session.preview_merge_all(MergeDirection::LeftToRight);
        // Right has 3 changed lines vs left's 2 -> 2 modified + 1 deleted from target perspective
        assert_eq!(preview.modified_lines, 2);
        assert_eq!(preview.deleted_lines, 1);
        assert_eq!(preview.added_lines, 0);

        assert!(session.merge_all(MergeDirection::LeftToRight));
        assert_eq!(session.hunk_count(), 0);
        assert_eq!(
            session.full_text(PaneSide::Right),
            session.full_text(PaneSide::Left)
        );
    }

    #[test]
    fn search_and_replace_all_works_with_undo() {
        let session = DiffSession::from_strings(
            "int retry = 3;\nint retry2 = 3;\n",
            "int retry = 5;\n",
            SyntaxLanguage::Java,
        );
        let opts = SearchOptions {
            case_sensitive: true,
            use_regex: false,
            search_left: true,
            search_right: true,
        };
        let matches = session.search("retry", opts, 100).unwrap();
        assert_eq!(matches.len(), 3);

        let replaced = session.replace_all("retry", "attempts", opts).unwrap();
        assert_eq!(replaced, 3);
        assert!(session.full_text(PaneSide::Left).contains("attempts2"));
        assert!(session.full_text(PaneSide::Right).contains("attempts = 5"));
    }

    #[test]
    fn paste_crlf_updates_line_ending_and_range_replace_clears_all() {
        let session = DiffSession::from_strings("", "", SyntaxLanguage::PlainText);

        // Paste 300 CRLF lines into Left and 300 LF lines (1 line changed) into Right
        let mut left_paste = String::new();
        let mut right_paste = String::new();
        for i in 0..300 {
            left_paste.push_str(&format!("row {i}: same content\r\n"));
            if i == 96 {
                right_paste.push_str(&format!("row {i}: DIFFERENT content\n"));
            } else {
                right_paste.push_str(&format!("row {i}: same content\n"));
            }
        }

        let g1 = session.apply_line_utf16_edit_fast(PaneSide::Left, 0, 0, 0, &left_paste);
        assert!(session.recompute_for_generation(g1));
        assert_eq!(session.side_meta(PaneSide::Left).line_ending, "CRLF");

        let g2 = session.apply_line_utf16_edit_fast(PaneSide::Right, 0, 0, 0, &right_paste);
        assert!(session.recompute_for_generation(g2));
        assert_eq!(session.side_meta(PaneSide::Right).line_ending, "LF");

        // Only 1 line should differ despite CRLF vs LF!
        let (_, hunks, added, deleted, modified) = session.diff_summary();
        assert_eq!((hunks, added, deleted, modified), (1, 0, 0, 1));

        // Select-all + paste replacement via range edit replaces entire left buffer cleanly
        let g3 = session.apply_range_utf16_edit_fast(PaneSide::Left, 0, 0, usize::MAX, 0, "fresh\n");
        assert!(session.recompute_for_generation(g3));
        assert_eq!(session.full_text(PaneSide::Left), "fresh\n");
        assert_eq!(session.side_meta(PaneSide::Left).line_ending, "LF");

        // Undo restores the 300 CRLF lines
        assert!(session.undo().is_some());
        assert_eq!(session.hunk_count(), 1);
    }
}
