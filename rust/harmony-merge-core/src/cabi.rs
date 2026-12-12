use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::Path;
use std::slice;

use crate::diff_engine::{DiffAlgorithmChoice, DiffHunk};
use crate::generator::{generate_many_hunks_pair, generate_synthetic_code_pair};
use crate::highlight::SyntaxLanguage;
use crate::ignore::IgnoreOptions;
use crate::io_safe::BackupMode;
use crate::search::{SearchMatch, SearchOptions};
use crate::session::{DiffSession, MergeDirection, PaneSide};

pub const HM_NO_LINE: u32 = u32::MAX;

#[repr(C)]
pub struct HmSessionHandle {
    inner: DiffSession,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct HmDiffSummary {
    pub total_unified_rows: u32,
    pub hunk_count: u32,
    pub added_lines: u32,
    pub deleted_lines: u32,
    pub modified_lines: u32,
    pub left_highlight_downgraded: u32,
    pub right_highlight_downgraded: u32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct HmFlatSpan {
    pub start: u32,
    pub len: u32,
    pub kind: u32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct HmVisibleRowMeta {
    pub unified_row: u32,
    pub left_line: u32,
    pub right_line: u32,
    pub left_kind: u32,
    pub right_kind: u32,
    pub hunk_index: u32,
    pub left_text_offset: u32,
    pub left_text_len: u32,
    pub right_text_offset: u32,
    pub right_text_len: u32,
    pub left_inline_offset: u32,
    pub left_inline_count: u32,
    pub right_inline_offset: u32,
    pub right_inline_count: u32,
    pub left_syntax_offset: u32,
    pub left_syntax_count: u32,
    pub right_syntax_offset: u32,
    pub right_syntax_count: u32,
    pub flags: u32,
}

#[repr(C)]
pub struct HmViewportBatch {
    pub rows: *const HmVisibleRowMeta,
    pub row_count: u32,
    pub text_bytes: *const u8,
    pub text_bytes_len: u32,
    pub inline_spans: *const HmFlatSpan,
    pub inline_span_count: u32,
    pub syntax_spans: *const HmFlatSpan,
    pub syntax_span_count: u32,
    _owner: *mut ViewportBatchOwner,
}

struct ViewportBatchOwner {
    _rows: Vec<HmVisibleRowMeta>,
    _text: Vec<u8>,
    _inline: Vec<HmFlatSpan>,
    _syntax: Vec<HmFlatSpan>,
}

#[repr(C)]
pub struct HmHunkBuffer {
    pub ptr: *const DiffHunk,
    pub len: u32,
    _cap: u32,
}

#[repr(C)]
pub struct HmSideMeta {
    pub path: *mut c_char,
    pub encoding_name: *mut c_char,
    pub line_ending: *mut c_char,
    pub is_binary: u32,
    pub is_dirty: u32,
    pub is_read_only: u32,
    pub language_id: u32,
}

#[repr(C)]
pub struct HmMergeAllPreview {
    pub hunk_count: u32,
    pub added_lines: u32,
    pub modified_lines: u32,
    pub deleted_lines: u32,
    pub added_ranges: *mut c_char,
    pub modified_ranges: *mut c_char,
    pub deleted_ranges: *mut c_char,
    pub target_dirty: u32,
    pub target_external_changed: u32,
    pub target_disk_mtime_secs: u64,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct HmExternalChange {
    pub changed: u32,
    pub exists_on_disk: u32,
    pub current_mtime_secs: u64,
    pub current_file_size: u64,
}

#[repr(C)]
pub struct HmSaveResult {
    pub ok: u32,
    pub message: *mut c_char,
}

#[repr(C)]
pub struct HmSearchResult {
    pub ptr: *const SearchMatch,
    pub len: u32,
    _cap: u32,
    pub error_message: *mut c_char,
}

fn to_c_string(s: &str) -> *mut c_char {
    CString::new(s.replace('\0', ""))
        .unwrap_or_else(|_| CString::new("").unwrap())
        .into_raw()
}

unsafe fn from_c_str(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok().map(|s| s.to_string())
}

#[no_mangle]
pub unsafe extern "C" fn hm_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_create_from_utf8(
    left_ptr: *const u8,
    left_len: usize,
    right_ptr: *const u8,
    right_len: usize,
    language_id: u32,
) -> *mut HmSessionHandle {
    let left_bytes = if left_ptr.is_null() || left_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(left_ptr, left_len)
    };
    let right_bytes = if right_ptr.is_null() || right_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(right_ptr, right_len)
    };
    let left_str = String::from_utf8_lossy(left_bytes);
    let right_str = String::from_utf8_lossy(right_bytes);
    let lang = SyntaxLanguage::from_u32(language_id);
    let session = DiffSession::from_strings(&left_str, &right_str, lang);
    Box::into_raw(Box::new(HmSessionHandle { inner: session }))
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_create_from_files(
    left_path: *const c_char,
    right_path: *const c_char,
    language_id: u32,
) -> *mut HmSessionHandle {
    let Some(lp) = from_c_str(left_path) else {
        return std::ptr::null_mut();
    };
    let Some(rp) = from_c_str(right_path) else {
        return std::ptr::null_mut();
    };
    let lang = SyntaxLanguage::from_u32(language_id);
    match DiffSession::from_files(lp, rp, lang) {
        Ok(session) => Box::into_raw(Box::new(HmSessionHandle { inner: session })),
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "C" fn hm_session_create_synthetic_code(
    line_count: u32,
    change_percent: u32,
    include_edge_cases: u32,
    language_id: u32,
) -> *mut HmSessionHandle {
    let pair = generate_synthetic_code_pair(
        line_count as usize,
        change_percent,
        include_edge_cases != 0,
    );
    let lang = SyntaxLanguage::from_u32(language_id);
    let session = DiffSession::from_strings(&pair.left, &pair.right, lang);
    Box::into_raw(Box::new(HmSessionHandle { inner: session }))
}

#[no_mangle]
pub extern "C" fn hm_session_create_many_hunks(target_hunks: u32) -> *mut HmSessionHandle {
    let pair = generate_many_hunks_pair(target_hunks as usize);
    let session = DiffSession::from_strings(&pair.left, &pair.right, SyntaxLanguage::PlainText);
    Box::into_raw(Box::new(HmSessionHandle { inner: session }))
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_free(handle: *mut HmSessionHandle) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_summary(handle: *const HmSessionHandle) -> HmDiffSummary {
    if handle.is_null() {
        return HmDiffSummary {
            total_unified_rows: 0,
            hunk_count: 0,
            added_lines: 0,
            deleted_lines: 0,
            modified_lines: 0,
            left_highlight_downgraded: 0,
            right_highlight_downgraded: 0,
        };
    }
    let session = &(*handle).inner;
    let (total_unified_rows, hunk_count, added_lines, deleted_lines, modified_lines) =
        session.diff_summary();
    let (l_dg, r_dg) = session.is_highlight_downgraded();
    HmDiffSummary {
        total_unified_rows,
        hunk_count,
        added_lines,
        deleted_lines,
        modified_lines,
        left_highlight_downgraded: l_dg as u32,
        right_highlight_downgraded: r_dg as u32,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_export_hunks_flat(handle: *const HmSessionHandle) -> HmHunkBuffer {
    if handle.is_null() {
        return HmHunkBuffer {
            ptr: std::ptr::null(),
            len: 0,
            _cap: 0,
        };
    }
    let vec = (*handle).inner.hunks_cloned();
    let len = vec.len() as u32;
    let cap = vec.capacity() as u32;
    let ptr = vec.as_ptr();
    std::mem::forget(vec);
    HmHunkBuffer { ptr, len, _cap: cap }
}

#[no_mangle]
pub unsafe extern "C" fn hm_hunk_buffer_free(buf: HmHunkBuffer) {
    if !buf.ptr.is_null() && buf._cap > 0 {
        drop(Vec::from_raw_parts(
            buf.ptr as *mut DiffHunk,
            buf.len as usize,
            buf._cap as usize,
        ));
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_fetch_viewport(
    handle: *const HmSessionHandle,
    start_row: u32,
    count: u32,
) -> HmViewportBatch {
    if handle.is_null() || count == 0 {
        return HmViewportBatch {
            rows: std::ptr::null(),
            row_count: 0,
            text_bytes: std::ptr::null(),
            text_bytes_len: 0,
            inline_spans: std::ptr::null(),
            inline_span_count: 0,
            syntax_spans: std::ptr::null(),
            syntax_span_count: 0,
            _owner: std::ptr::null_mut(),
        };
    }

    let visible = (*handle).inner.visible_rows(start_row, count);
    let mut rows = Vec::with_capacity(visible.len());
    let mut text = Vec::with_capacity(visible.len() * 128);
    let mut inline = Vec::with_capacity(visible.len() * 4);
    let mut syntax = Vec::with_capacity(visible.len() * 8);

    for r in visible {
        let left_text_offset = text.len() as u32;
        text.extend_from_slice(r.left_text.as_bytes());
        let left_text_len = r.left_text.len() as u32;

        let right_text_offset = text.len() as u32;
        text.extend_from_slice(r.right_text.as_bytes());
        let right_text_len = r.right_text.len() as u32;

        let left_inline_offset = inline.len() as u32;
        for s in &r.left_inline_spans {
            inline.push(HmFlatSpan {
                start: s.start,
                len: s.len,
                kind: 1,
            });
        }
        let left_inline_count = r.left_inline_spans.len() as u32;

        let right_inline_offset = inline.len() as u32;
        for s in &r.right_inline_spans {
            inline.push(HmFlatSpan {
                start: s.start,
                len: s.len,
                kind: 1,
            });
        }
        let right_inline_count = r.right_inline_spans.len() as u32;

        let left_syntax_offset = syntax.len() as u32;
        for s in &r.left_syntax_spans {
            syntax.push(HmFlatSpan {
                start: s.start,
                len: s.len,
                kind: s.kind,
            });
        }
        let left_syntax_count = r.left_syntax_spans.len() as u32;

        let right_syntax_offset = syntax.len() as u32;
        for s in &r.right_syntax_spans {
            syntax.push(HmFlatSpan {
                start: s.start,
                len: s.len,
                kind: s.kind,
            });
        }
        let right_syntax_count = r.right_syntax_spans.len() as u32;

        rows.push(HmVisibleRowMeta {
            unified_row: r.unified_row,
            left_line: r.left_line.unwrap_or(HM_NO_LINE),
            right_line: r.right_line.unwrap_or(HM_NO_LINE),
            left_kind: r.left_kind as u32,
            right_kind: r.right_kind as u32,
            hunk_index: r.hunk_index.unwrap_or(HM_NO_LINE),
            left_text_offset,
            left_text_len,
            right_text_offset,
            right_text_len,
            left_inline_offset,
            left_inline_count,
            right_inline_offset,
            right_inline_count,
            left_syntax_offset,
            left_syntax_count,
            right_syntax_offset,
            right_syntax_count,
            flags: if r.inline_circuit_broken { 1 } else { 0 },
        });
    }

    let owner = Box::new(ViewportBatchOwner {
        _rows: rows,
        _text: text,
        _inline: inline,
        _syntax: syntax,
    });
    HmViewportBatch {
        rows: owner._rows.as_ptr(),
        row_count: owner._rows.len() as u32,
        text_bytes: owner._text.as_ptr(),
        text_bytes_len: owner._text.len() as u32,
        inline_spans: owner._inline.as_ptr(),
        inline_span_count: owner._inline.len() as u32,
        syntax_spans: owner._syntax.as_ptr(),
        syntax_span_count: owner._syntax.len() as u32,
        _owner: Box::into_raw(owner),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_viewport_batch_free(batch: HmViewportBatch) {
    if !batch._owner.is_null() {
        drop(Box::from_raw(batch._owner));
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_apply_line_utf16_edit(
    handle: *const HmSessionHandle,
    is_right: u32,
    line_idx: u32,
    utf16_start: u32,
    utf16_deleted_len: u32,
    inserted_utf8_ptr: *const u8,
    inserted_utf8_len: usize,
) -> u64 {
    if handle.is_null() {
        return 0;
    }
    let bytes = if inserted_utf8_ptr.is_null() || inserted_utf8_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(inserted_utf8_ptr, inserted_utf8_len)
    };
    let inserted = String::from_utf8_lossy(bytes);
    let side = if is_right != 0 {
        PaneSide::Right
    } else {
        PaneSide::Left
    };
    (*handle).inner.apply_line_utf16_edit_fast(
        side,
        line_idx as usize,
        utf16_start as usize,
        utf16_deleted_len as usize,
        &inserted,
    )
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_apply_range_utf16_edit(
    handle: *const HmSessionHandle,
    is_right: u32,
    start_line: u32,
    start_utf16: u32,
    end_line: u32,
    end_utf16: u32,
    inserted_utf8_ptr: *const u8,
    inserted_utf8_len: usize,
) -> u64 {
    if handle.is_null() {
        return 0;
    }
    let bytes = if inserted_utf8_ptr.is_null() || inserted_utf8_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(inserted_utf8_ptr, inserted_utf8_len)
    };
    let inserted = String::from_utf8_lossy(bytes);
    let side = if is_right != 0 {
        PaneSide::Right
    } else {
        PaneSide::Left
    };
    let resolved_end_line = if end_line == u32::MAX {
        usize::MAX
    } else {
        end_line as usize
    };
    (*handle).inner.apply_range_utf16_edit_fast(
        side,
        start_line as usize,
        start_utf16 as usize,
        resolved_end_line,
        end_utf16 as usize,
        &inserted,
    )
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_recompute_generation(
    handle: *const HmSessionHandle,
    generation: u64,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    if (*handle).inner.recompute_for_generation(generation) {
        1
    } else {
        0
    }
}

// MARK: - Phase 2 C ABI: Merge, Undo/Redo, Meta, Files, Ignore Rules, Search/Replace

#[no_mangle]
pub unsafe extern "C" fn hm_session_merge_hunk(
    handle: *const HmSessionHandle,
    hunk_index: u32,
    direction: u32,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let dir = if direction == 0 {
        MergeDirection::LeftToRight
    } else {
        MergeDirection::RightToLeft
    };
    if (*handle).inner.merge_hunk(hunk_index as usize, dir) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_merge_unified_range(
    handle: *const HmSessionHandle,
    start_row: u32,
    end_row: u32,
    direction: u32,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let dir = if direction == 0 {
        MergeDirection::LeftToRight
    } else {
        MergeDirection::RightToLeft
    };
    if (*handle)
        .inner
        .merge_unified_row_range(start_row, end_row, dir)
    {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_preview_merge_all(
    handle: *const HmSessionHandle,
    direction: u32,
) -> HmMergeAllPreview {
    if handle.is_null() {
        return HmMergeAllPreview {
            hunk_count: 0,
            added_lines: 0,
            modified_lines: 0,
            deleted_lines: 0,
            added_ranges: std::ptr::null_mut(),
            modified_ranges: std::ptr::null_mut(),
            deleted_ranges: std::ptr::null_mut(),
            target_dirty: 0,
            target_external_changed: 0,
            target_disk_mtime_secs: 0,
        };
    }
    let dir = if direction == 0 {
        MergeDirection::LeftToRight
    } else {
        MergeDirection::RightToLeft
    };
    let p = (*handle).inner.preview_merge_all(dir);
    HmMergeAllPreview {
        hunk_count: p.hunk_count,
        added_lines: p.added_lines,
        modified_lines: p.modified_lines,
        deleted_lines: p.deleted_lines,
        added_ranges: to_c_string(&p.added_ranges),
        modified_ranges: to_c_string(&p.modified_ranges),
        deleted_ranges: to_c_string(&p.deleted_ranges),
        target_dirty: p.target_dirty as u32,
        target_external_changed: p.target_external_changed as u32,
        target_disk_mtime_secs: p.target_disk_mtime_secs,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge_all_preview_free(p: HmMergeAllPreview) {
    hm_string_free(p.added_ranges);
    hm_string_free(p.modified_ranges);
    hm_string_free(p.deleted_ranges);
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_merge_all(
    handle: *const HmSessionHandle,
    direction: u32,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let dir = if direction == 0 {
        MergeDirection::LeftToRight
    } else {
        MergeDirection::RightToLeft
    };
    if (*handle).inner.merge_all(dir) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_undo(
    handle: *const HmSessionHandle,
    out_side: *mut u32,
) -> *mut c_char {
    if handle.is_null() {
        return std::ptr::null_mut();
    }
    match (*handle).inner.undo() {
        Some((side, label)) => {
            if !out_side.is_null() {
                *out_side = side as u32;
            }
            to_c_string(&label)
        }
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_redo(
    handle: *const HmSessionHandle,
    out_side: *mut u32,
) -> *mut c_char {
    if handle.is_null() {
        return std::ptr::null_mut();
    }
    match (*handle).inner.redo() {
        Some((side, label)) => {
            if !out_side.is_null() {
                *out_side = side as u32;
            }
            to_c_string(&label)
        }
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_can_undo_redo(
    handle: *const HmSessionHandle,
    out_can_undo: *mut u32,
    out_can_redo: *mut u32,
) {
    if handle.is_null() {
        return;
    }
    let (u, r) = (*handle).inner.can_undo_redo();
    if !out_can_undo.is_null() {
        *out_can_undo = u as u32;
    }
    if !out_can_redo.is_null() {
        *out_can_redo = r as u32;
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_side_meta(
    handle: *const HmSessionHandle,
    side: u32,
) -> HmSideMeta {
    if handle.is_null() {
        return HmSideMeta {
            path: std::ptr::null_mut(),
            encoding_name: std::ptr::null_mut(),
            line_ending: std::ptr::null_mut(),
            is_binary: 0,
            is_dirty: 0,
            is_read_only: 0,
            language_id: 0,
        };
    }
    let s = if side == 0 {
        PaneSide::Left
    } else {
        PaneSide::Right
    };
    let m = (*handle).inner.side_meta(s);
    HmSideMeta {
        path: m
            .path
            .as_deref()
            .map(to_c_string)
            .unwrap_or(std::ptr::null_mut()),
        encoding_name: to_c_string(&m.encoding_name),
        line_ending: to_c_string(&m.line_ending),
        is_binary: m.is_binary as u32,
        is_dirty: m.is_dirty as u32,
        is_read_only: m.is_read_only as u32,
        language_id: m.language as u32,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_side_meta_free(meta: HmSideMeta) {
    hm_string_free(meta.path);
    hm_string_free(meta.encoding_name);
    hm_string_free(meta.line_ending);
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_set_read_only(
    handle: *const HmSessionHandle,
    side: u32,
    read_only: u32,
) {
    if handle.is_null() {
        return;
    }
    let s = if side == 0 {
        PaneSide::Left
    } else {
        PaneSide::Right
    };
    (*handle).inner.set_read_only(s, read_only != 0);
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_set_language(handle: *const HmSessionHandle, language_id: u32) {
    if handle.is_null() {
        return;
    }
    (*handle)
        .inner
        .set_language(SyntaxLanguage::from_u32(language_id));
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_set_algorithm(handle: *const HmSessionHandle, use_myers: u32) {
    if handle.is_null() {
        return;
    }
    (*handle).inner.set_algorithm(if use_myers != 0 {
        DiffAlgorithmChoice::Myers
    } else {
        DiffAlgorithmChoice::Histogram
    });
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_set_ignore_options(
    handle: *const HmSessionHandle,
    ignore_lead_trail: u32,
    ignore_all_ws: u32,
    ignore_inline_ws: u32,
    ignore_case: u32,
    ignore_eol: u32,
    regex_pattern: *const c_char,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let mut regex_patterns = Vec::new();
    if let Some(pat) = from_c_str(regex_pattern) {
        for line in pat.lines() {
            let trimmed = line.trim();
            if !trimmed.is_empty() {
                regex_patterns.push(trimmed.to_string());
            }
        }
    }
    let opts = IgnoreOptions {
        ignore_leading_trailing_whitespace: ignore_lead_trail != 0,
        ignore_all_whitespace: ignore_all_ws != 0,
        ignore_inline_whitespace_changes: ignore_inline_ws != 0,
        ignore_case: ignore_case != 0,
        ignore_line_endings: ignore_eol != 0,
        regex_patterns,
    };
    if (*handle).inner.set_ignore_options(opts).is_ok() {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_load_file_side(
    handle: *const HmSessionHandle,
    side: u32,
    path: *const c_char,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let Some(p) = from_c_str(path) else {
        return 0;
    };
    let s = if side == 0 {
        PaneSide::Left
    } else {
        PaneSide::Right
    };
    if (*handle).inner.load_file_side(s, p).is_ok() {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_swap_sides(handle: *const HmSessionHandle) {
    if !handle.is_null() {
        (*handle).inner.swap_sides();
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_full_text(
    handle: *const HmSessionHandle,
    side: u32,
) -> *mut c_char {
    if handle.is_null() {
        return std::ptr::null_mut();
    }
    let s = if side == 0 {
        PaneSide::Left
    } else {
        PaneSide::Right
    };
    to_c_string(&(*handle).inner.full_text(s))
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_check_external_change(
    handle: *const HmSessionHandle,
    side: u32,
) -> HmExternalChange {
    if handle.is_null() {
        return HmExternalChange {
            changed: 0,
            exists_on_disk: 0,
            current_mtime_secs: 0,
            current_file_size: 0,
        };
    }
    let s = if side == 0 {
        PaneSide::Left
    } else {
        PaneSide::Right
    };
    let info = (*handle).inner.check_external_change_side(s);
    HmExternalChange {
        changed: info.changed as u32,
        exists_on_disk: info.exists_on_disk as u32,
        current_mtime_secs: info.current_mtime_secs,
        current_file_size: info.current_file_size,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_save_side(
    handle: *const HmSessionHandle,
    side: u32,
    override_path: *const c_char,
    backup_mode: u32,
) -> HmSaveResult {
    if handle.is_null() {
        return HmSaveResult {
            ok: 0,
            message: to_c_string("invalid session handle"),
        };
    }
    let s = if side == 0 {
        PaneSide::Left
    } else {
        PaneSide::Right
    };
    let override_str = from_c_str(override_path);
    let mode = match backup_mode {
        1 => BackupMode::BakFile,
        2 => BackupMode::HandledByCallerTrash,
        _ => BackupMode::None,
    };
    match (*handle)
        .inner
        .save_side(s, override_str.as_deref().map(Path::new), mode)
    {
        Ok(saved_path) => HmSaveResult {
            ok: 1,
            message: to_c_string(&saved_path),
        },
        Err(err) => HmSaveResult {
            ok: 0,
            message: to_c_string(&err.to_string()),
        },
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_save_result_free(res: HmSaveResult) {
    hm_string_free(res.message);
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_read_disk_text(
    handle: *const HmSessionHandle,
    side: u32,
) -> *mut c_char {
    if handle.is_null() {
        return std::ptr::null_mut();
    }
    let s = if side == 0 {
        PaneSide::Left
    } else {
        PaneSide::Right
    };
    match (*handle).inner.read_disk_text_for_side(s) {
        Ok(text) => to_c_string(&text),
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_search(
    handle: *const HmSessionHandle,
    query: *const c_char,
    case_sensitive: u32,
    use_regex: u32,
    search_left: u32,
    search_right: u32,
) -> HmSearchResult {
    if handle.is_null() {
        return HmSearchResult {
            ptr: std::ptr::null(),
            len: 0,
            _cap: 0,
            error_message: std::ptr::null_mut(),
        };
    }
    let Some(q) = from_c_str(query) else {
        return HmSearchResult {
            ptr: std::ptr::null(),
            len: 0,
            _cap: 0,
            error_message: std::ptr::null_mut(),
        };
    };
    let opts = SearchOptions {
        case_sensitive: case_sensitive != 0,
        use_regex: use_regex != 0,
        search_left: search_left != 0,
        search_right: search_right != 0,
    };
    match (*handle).inner.search(&q, opts, 20_000) {
        Ok(vec) => {
            let len = vec.len() as u32;
            let cap = vec.capacity() as u32;
            let ptr = vec.as_ptr();
            std::mem::forget(vec);
            HmSearchResult {
                ptr,
                len,
                _cap: cap,
                error_message: std::ptr::null_mut(),
            }
        }
        Err(err) => HmSearchResult {
            ptr: std::ptr::null(),
            len: 0,
            _cap: 0,
            error_message: to_c_string(&err.to_string()),
        },
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_search_result_free(res: HmSearchResult) {
    if !res.ptr.is_null() && res._cap > 0 {
        drop(Vec::from_raw_parts(
            res.ptr as *mut SearchMatch,
            res.len as usize,
            res._cap as usize,
        ));
    }
    hm_string_free(res.error_message);
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_unified_row_for_side_line(
    handle: *const HmSessionHandle,
    side: u32,
    line_idx: u32,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let s = if side == 0 {
        PaneSide::Left
    } else {
        PaneSide::Right
    };
    (*handle).inner.unified_row_for_side_line(s, line_idx)
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_replace_match(
    handle: *const HmSessionHandle,
    side: u32,
    line_idx: u32,
    byte_start: u32,
    byte_len: u32,
    replacement: *const c_char,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let rep = from_c_str(replacement).unwrap_or_default();
    let m = SearchMatch {
        side,
        line_idx,
        byte_start,
        byte_len,
    };
    if (*handle).inner.replace_match(m, &rep) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_replace_all(
    handle: *const HmSessionHandle,
    query: *const c_char,
    replacement: *const c_char,
    case_sensitive: u32,
    use_regex: u32,
    search_left: u32,
    search_right: u32,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let Some(q) = from_c_str(query) else {
        return 0;
    };
    let rep = from_c_str(replacement).unwrap_or_default();
    let opts = SearchOptions {
        case_sensitive: case_sensitive != 0,
        use_regex: use_regex != 0,
        search_left: search_left != 0,
        search_right: search_right != 0,
    };
    (*handle).inner.replace_all(&q, &rep, opts).unwrap_or(0)
}

// MARK: - Phase 5: Manual Synchronization Links C ABI

#[repr(C)]
pub struct HmSyncLink {
    pub left_line: u32,
    pub right_line: u32,
    pub unified_row: u32,
}

#[repr(C)]
pub struct HmSyncLinkBuffer {
    pub ptr: *const HmSyncLink,
    pub len: u32,
    pub _cap: u32,
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_add_sync_link(
    handle: *const HmSessionHandle,
    left_line: u32,
    right_line: u32,
) -> HmSaveResult {
    if handle.is_null() {
        return HmSaveResult {
            ok: 0,
            message: to_c_string("invalid session handle"),
        };
    }
    match (*handle).inner.add_sync_link(left_line, right_line) {
        Ok(cnt) => HmSaveResult {
            ok: 1,
            message: to_c_string(&format!("已设置对齐锚点（共 {cnt} 处）")),
        },
        Err(msg) => HmSaveResult {
            ok: 0,
            message: to_c_string(&msg),
        },
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_remove_sync_link(
    handle: *const HmSessionHandle,
    left_line: u32,
    right_line: u32,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    if (*handle).inner.remove_sync_link(left_line, right_line) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_clear_sync_links(handle: *const HmSessionHandle) -> u32 {
    if handle.is_null() {
        return 0;
    }
    if (*handle).inner.clear_sync_links() {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_session_export_sync_links(
    handle: *const HmSessionHandle,
) -> HmSyncLinkBuffer {
    if handle.is_null() {
        return HmSyncLinkBuffer {
            ptr: std::ptr::null(),
            len: 0,
            _cap: 0,
        };
    }
    let vec: Vec<HmSyncLink> = (*handle)
        .inner
        .sync_links_with_unified_rows()
        .into_iter()
        .map(|(l, r, u)| HmSyncLink {
            left_line: l,
            right_line: r,
            unified_row: u,
        })
        .collect();
    let ptr = vec.as_ptr();
    let len = vec.len() as u32;
    let cap = vec.capacity() as u32;
    std::mem::forget(vec);
    HmSyncLinkBuffer {
        ptr,
        len,
        _cap: cap,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_sync_links_free(buf: HmSyncLinkBuffer) {
    if !buf.ptr.is_null() && buf._cap > 0 {
        let _ = Vec::from_raw_parts(
            buf.ptr as *mut HmSyncLink,
            buf.len as usize,
            buf._cap as usize,
        );
    }
}
