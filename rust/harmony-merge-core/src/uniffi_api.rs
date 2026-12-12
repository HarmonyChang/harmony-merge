use std::sync::Arc;

use crate::diff_engine::{DiffAlgorithmChoice, RowKind};
use crate::generator::{generate_many_hunks_pair, generate_synthetic_code_pair};
use crate::highlight::SyntaxLanguage;
use crate::ignore::IgnoreOptions;
use crate::session::{DiffSession, PaneSide};

#[derive(Debug, Clone, uniffi::Record)]
pub struct UniffiDiffHunk {
    pub left_start: u32,
    pub left_count: u32,
    pub right_start: u32,
    pub right_count: u32,
    pub unified_start: u32,
    pub unified_count: u32,
    pub kind: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct UniffiSpan {
    pub start: u32,
    pub len: u32,
    pub kind: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct UniffiVisibleRow {
    pub unified_row: u32,
    pub left_line: Option<u32>,
    pub right_line: Option<u32>,
    pub left_kind: u32,
    pub right_kind: u32,
    pub hunk_index: Option<u32>,
    pub left_text: String,
    pub right_text: String,
    pub left_inline_spans: Vec<UniffiSpan>,
    pub right_inline_spans: Vec<UniffiSpan>,
    pub left_syntax_spans: Vec<UniffiSpan>,
    pub right_syntax_spans: Vec<UniffiSpan>,
    pub inline_circuit_broken: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct UniffiDiffSummary {
    pub total_unified_rows: u32,
    pub hunk_count: u32,
    pub added_lines: u32,
    pub deleted_lines: u32,
    pub modified_lines: u32,
    pub left_encoding: String,
    pub left_eol: String,
    pub right_encoding: String,
    pub right_eol: String,
}

#[derive(uniffi::Object)]
pub struct UniffiDiffSession {
    inner: Arc<DiffSession>,
}

#[uniffi::export]
impl UniffiDiffSession {
    #[uniffi::constructor]
    pub fn from_strings(left: String, right: String, language_id: u32) -> Arc<Self> {
        let lang = SyntaxLanguage::from_u32(language_id);
        Arc::new(Self {
            inner: Arc::new(DiffSession::from_strings(&left, &right, lang)),
        })
    }

    #[uniffi::constructor]
    pub fn synthetic_code(line_count: u32, change_percent: u32, language_id: u32) -> Arc<Self> {
        let pair = generate_synthetic_code_pair(line_count as usize, change_percent, true);
        let lang = SyntaxLanguage::from_u32(language_id);
        Arc::new(Self {
            inner: Arc::new(DiffSession::from_strings(&pair.left, &pair.right, lang)),
        })
    }

    #[uniffi::constructor]
    pub fn synthetic_many_hunks(target_hunks: u32) -> Arc<Self> {
        let pair = generate_many_hunks_pair(target_hunks as usize);
        Arc::new(Self {
            inner: Arc::new(DiffSession::from_strings(
                &pair.left,
                &pair.right,
                SyntaxLanguage::PlainText,
            )),
        })
    }

    pub fn summary(&self) -> UniffiDiffSummary {
        let (total_unified_rows, hunk_count, added_lines, deleted_lines, modified_lines) =
            self.inner.diff_summary();
        let (left_encoding, left_eol, right_encoding, right_eol) = self.inner.encoding_labels();
        UniffiDiffSummary {
            total_unified_rows,
            hunk_count,
            added_lines,
            deleted_lines,
            modified_lines,
            left_encoding,
            left_eol,
            right_encoding,
            right_eol,
        }
    }

    /// Serialized Vec<Record> path used in Spike B to benchmark UniFFI vs flat C ABI.
    pub fn all_hunks(&self) -> Vec<UniffiDiffHunk> {
        self.inner.with_hunks(|hunks| {
            hunks
                .iter()
                .map(|h| UniffiDiffHunk {
                    left_start: h.left_start,
                    left_count: h.left_count,
                    right_start: h.right_start,
                    right_count: h.right_count,
                    unified_start: h.unified_start,
                    unified_count: h.unified_count,
                    kind: h.kind,
                })
                .collect()
        })
    }

    pub fn visible_rows(&self, start_row: u32, count: u32) -> Vec<UniffiVisibleRow> {
        self.inner
            .visible_rows(start_row, count)
            .into_iter()
            .map(|r| UniffiVisibleRow {
                unified_row: r.unified_row,
                left_line: r.left_line,
                right_line: r.right_line,
                left_kind: r.left_kind as u32,
                right_kind: r.right_kind as u32,
                hunk_index: r.hunk_index,
                left_text: r.left_text,
                right_text: r.right_text,
                left_inline_spans: r
                    .left_inline_spans
                    .into_iter()
                    .map(|s| UniffiSpan {
                        start: s.start,
                        len: s.len,
                        kind: RowKind::Modified as u32,
                    })
                    .collect(),
                right_inline_spans: r
                    .right_inline_spans
                    .into_iter()
                    .map(|s| UniffiSpan {
                        start: s.start,
                        len: s.len,
                        kind: RowKind::Modified as u32,
                    })
                    .collect(),
                left_syntax_spans: r
                    .left_syntax_spans
                    .into_iter()
                    .map(|s| UniffiSpan {
                        start: s.start,
                        len: s.len,
                        kind: s.kind,
                    })
                    .collect(),
                right_syntax_spans: r
                    .right_syntax_spans
                    .into_iter()
                    .map(|s| UniffiSpan {
                        start: s.start,
                        len: s.len,
                        kind: s.kind,
                    })
                    .collect(),
                inline_circuit_broken: r.inline_circuit_broken,
            })
            .collect()
    }

    pub fn apply_line_edit(
        &self,
        is_right: bool,
        line_idx: u32,
        utf16_start: u32,
        utf16_deleted_len: u32,
        inserted_text: String,
    ) -> u64 {
        let side = if is_right {
            PaneSide::Right
        } else {
            PaneSide::Left
        };
        self.inner.apply_line_utf16_edit_and_recompute(
            side,
            line_idx as usize,
            utf16_start as usize,
            utf16_deleted_len as usize,
            &inserted_text,
        )
    }

    pub fn set_algorithm(&self, use_myers: bool) -> u64 {
        self.inner.set_algorithm(if use_myers {
            DiffAlgorithmChoice::Myers
        } else {
            DiffAlgorithmChoice::Histogram
        })
    }

    pub fn set_ignore_whitespace(&self, ignore_all: bool, ignore_case: bool) -> u64 {
        self.inner
            .set_ignore_options(IgnoreOptions {
                ignore_all_whitespace: ignore_all,
                ignore_case,
                ..Default::default()
            })
            .unwrap_or_else(|_| self.inner.generation())
    }
}
