use std::ffi::{c_char, c_void, CStr, CString};
use std::path::{Path, PathBuf};

use crate::cabi::HmSaveResult;
use crate::io_safe::BackupMode;
use crate::merge3::{Merge3Resolution, ThreeWayMergeSession};

pub struct HmMerge3Handle {
    pub inner: ThreeWayMergeSession,
}

const HM_NO_LINE: u32 = u32::MAX;

#[repr(C)]
pub struct HmMerge3Summary {
    pub total_unified_rows: u32,
    pub total_output_lines: u32,
    pub block_count: u32,
    pub conflict_count: u32,
    pub unresolved_conflict_count: u32,
    pub auto_merged_count: u32,
    pub is_dirty: u32,
    pub saved_cleanly: u32,
    pub can_undo: u32,
    pub can_redo: u32,
}

#[repr(C)]
pub struct HmMerge3BlockMeta {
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
    pub kind: u32,
    pub resolution: u32,
}

#[repr(C)]
pub struct HmMerge3BlockBuffer {
    pub ptr: *const HmMerge3BlockMeta,
    pub len: u32,
    pub _cap: u32,
}

#[repr(C)]
pub struct HmMerge3RowMeta {
    pub unified_row: u32,
    pub block_index: u32,
    pub block_kind: u32,
    pub resolution: u32,
    pub left_line: u32,
    pub base_line: u32,
    pub right_line: u32,
    pub left_text_offset: u32,
    pub left_text_len: u32,
    pub base_text_offset: u32,
    pub base_text_len: u32,
    pub right_text_offset: u32,
    pub right_text_len: u32,
    pub flags: u32, // bit0: left_filler, bit1: base_filler, bit2: right_filler
}

struct Merge3RowOwner {
    rows: Vec<HmMerge3RowMeta>,
    text_bytes: Vec<u8>,
}

#[repr(C)]
pub struct HmMerge3RowBatch {
    pub rows: *const HmMerge3RowMeta,
    pub row_count: u32,
    pub text_bytes: *const u8,
    pub text_bytes_len: u32,
    pub _owner: *mut c_void,
}

#[repr(C)]
pub struct HmMerge3OutputLineMeta {
    pub line_index: u32,
    pub block_index: u32,
    pub block_kind: u32,
    pub resolution: u32,
    pub text_offset: u32,
    pub text_len: u32,
}

struct Merge3OutputOwner {
    lines: Vec<HmMerge3OutputLineMeta>,
    text_bytes: Vec<u8>,
}

#[repr(C)]
pub struct HmMerge3OutputBatch {
    pub lines: *const HmMerge3OutputLineMeta,
    pub line_count: u32,
    pub text_bytes: *const u8,
    pub text_bytes_len: u32,
    pub _owner: *mut c_void,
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

fn resolution_from_u32(v: u32) -> Merge3Resolution {
    match v {
        1 => Merge3Resolution::UseLeft,
        2 => Merge3Resolution::UseRight,
        3 => Merge3Resolution::UseBase,
        4 => Merge3Resolution::UseBothLeftFirst,
        5 => Merge3Resolution::UseBothRightFirst,
        6 => Merge3Resolution::Custom,
        _ => Merge3Resolution::Unresolved,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_create_from_files(
    base_path: *const c_char,
    left_path: *const c_char,
    right_path: *const c_char,
    output_path: *const c_char,
) -> *mut HmMerge3Handle {
    let (Some(bp), Some(lp), Some(rp)) = (
        from_c_str(base_path),
        from_c_str(left_path),
        from_c_str(right_path),
    ) else {
        return std::ptr::null_mut();
    };
    let op = from_c_str(output_path).filter(|s| !s.is_empty());
    let op_ref = op.as_deref().map(Path::new);
    match ThreeWayMergeSession::from_files(Path::new(&bp), Path::new(&lp), Path::new(&rp), op_ref) {
        Ok(sess) => Box::into_raw(Box::new(HmMerge3Handle { inner: sess })),
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_create_from_strings(
    base_str: *const c_char,
    left_str: *const c_char,
    right_str: *const c_char,
    output_path: *const c_char,
) -> *mut HmMerge3Handle {
    let b = from_c_str(base_str).unwrap_or_default();
    let l = from_c_str(left_str).unwrap_or_default();
    let r = from_c_str(right_str).unwrap_or_default();
    let op = from_c_str(output_path)
        .filter(|s| !s.is_empty())
        .map(PathBuf::from);
    let sess = ThreeWayMergeSession::from_strings(&b, &l, &r, op);
    Box::into_raw(Box::new(HmMerge3Handle { inner: sess }))
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_free(handle: *mut HmMerge3Handle) {
    if !handle.is_null() {
        let _ = Box::from_raw(handle);
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_summary(handle: *const HmMerge3Handle) -> HmMerge3Summary {
    if handle.is_null() {
        return HmMerge3Summary {
            total_unified_rows: 0,
            total_output_lines: 0,
            block_count: 0,
            conflict_count: 0,
            unresolved_conflict_count: 0,
            auto_merged_count: 0,
            is_dirty: 0,
            saved_cleanly: 0,
            can_undo: 0,
            can_redo: 0,
        };
    }
    let s = (*handle).inner.summary();
    HmMerge3Summary {
        total_unified_rows: s.total_unified_rows,
        total_output_lines: s.total_output_lines,
        block_count: s.block_count,
        conflict_count: s.conflict_count,
        unresolved_conflict_count: s.unresolved_conflict_count,
        auto_merged_count: s.auto_merged_count,
        is_dirty: u32::from(s.is_dirty),
        saved_cleanly: u32::from(s.saved_cleanly),
        can_undo: u32::from(s.can_undo),
        can_redo: u32::from(s.can_redo),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_export_blocks(
    handle: *const HmMerge3Handle,
) -> HmMerge3BlockBuffer {
    if handle.is_null() {
        return HmMerge3BlockBuffer {
            ptr: std::ptr::null(),
            len: 0,
            _cap: 0,
        };
    }
    let vec: Vec<HmMerge3BlockMeta> = (*handle)
        .inner
        .blocks()
        .into_iter()
        .map(|b| HmMerge3BlockMeta {
            base_start: b.base_start,
            base_count: b.base_count,
            left_start: b.left_start,
            left_count: b.left_count,
            right_start: b.right_start,
            right_count: b.right_count,
            unified_start: b.unified_start,
            unified_count: b.unified_count,
            out_start: b.out_start,
            out_count: b.out_count,
            kind: b.kind as u32,
            resolution: b.resolution as u32,
        })
        .collect();
    let ptr = vec.as_ptr();
    let len = vec.len() as u32;
    let cap = vec.capacity() as u32;
    std::mem::forget(vec);
    HmMerge3BlockBuffer {
        ptr,
        len,
        _cap: cap,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_blocks_free(buf: HmMerge3BlockBuffer) {
    if !buf.ptr.is_null() && buf._cap > 0 {
        let _ = Vec::from_raw_parts(
            buf.ptr as *mut HmMerge3BlockMeta,
            buf.len as usize,
            buf._cap as usize,
        );
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_get_viewport_rows(
    handle: *const HmMerge3Handle,
    start_row: u32,
    end_row: u32,
) -> HmMerge3RowBatch {
    if handle.is_null() {
        return HmMerge3RowBatch {
            rows: std::ptr::null(),
            row_count: 0,
            text_bytes: std::ptr::null(),
            text_bytes_len: 0,
            _owner: std::ptr::null_mut(),
        };
    }
    let raw_rows = (*handle).inner.viewport_rows(start_row, end_row);
    let mut rows = Vec::with_capacity(raw_rows.len());
    let mut text_bytes = Vec::new();

    for r in raw_rows {
        let lo = text_bytes.len() as u32;
        text_bytes.extend_from_slice(r.left_text.as_bytes());
        let ll = r.left_text.len() as u32;

        let bo = text_bytes.len() as u32;
        text_bytes.extend_from_slice(r.base_text.as_bytes());
        let bl = r.base_text.len() as u32;

        let ro = text_bytes.len() as u32;
        text_bytes.extend_from_slice(r.right_text.as_bytes());
        let rl = r.right_text.len() as u32;

        let mut flags = 0u32;
        if r.left_is_filler {
            flags |= 1;
        }
        if r.base_is_filler {
            flags |= 2;
        }
        if r.right_is_filler {
            flags |= 4;
        }

        rows.push(HmMerge3RowMeta {
            unified_row: r.unified_row,
            block_index: r.block_index,
            block_kind: r.block_kind as u32,
            resolution: r.resolution as u32,
            left_line: r.left_line.unwrap_or(HM_NO_LINE),
            base_line: r.base_line.unwrap_or(HM_NO_LINE),
            right_line: r.right_line.unwrap_or(HM_NO_LINE),
            left_text_offset: lo,
            left_text_len: ll,
            base_text_offset: bo,
            base_text_len: bl,
            right_text_offset: ro,
            right_text_len: rl,
            flags,
        });
    }

    let owner = Box::new(Merge3RowOwner { rows, text_bytes });
    let batch = HmMerge3RowBatch {
        rows: owner.rows.as_ptr(),
        row_count: owner.rows.len() as u32,
        text_bytes: owner.text_bytes.as_ptr(),
        text_bytes_len: owner.text_bytes.len() as u32,
        _owner: Box::into_raw(owner) as *mut c_void,
    };
    batch
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_row_batch_free(batch: HmMerge3RowBatch) {
    if !batch._owner.is_null() {
        let _ = Box::from_raw(batch._owner as *mut Merge3RowOwner);
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_get_output_lines(
    handle: *const HmMerge3Handle,
    start_line: u32,
    end_line: u32,
) -> HmMerge3OutputBatch {
    if handle.is_null() {
        return HmMerge3OutputBatch {
            lines: std::ptr::null(),
            line_count: 0,
            text_bytes: std::ptr::null(),
            text_bytes_len: 0,
            _owner: std::ptr::null_mut(),
        };
    }
    let raw = (*handle).inner.output_lines_range(start_line, end_line);
    let mut lines = Vec::with_capacity(raw.len());
    let mut text_bytes = Vec::new();
    for item in raw {
        let offset = text_bytes.len() as u32;
        text_bytes.extend_from_slice(item.text.as_bytes());
        lines.push(HmMerge3OutputLineMeta {
            line_index: item.line_index,
            block_index: item.block_index,
            block_kind: item.block_kind as u32,
            resolution: item.resolution as u32,
            text_offset: offset,
            text_len: item.text.len() as u32,
        });
    }
    let owner = Box::new(Merge3OutputOwner { lines, text_bytes });
    HmMerge3OutputBatch {
        lines: owner.lines.as_ptr(),
        line_count: owner.lines.len() as u32,
        text_bytes: owner.text_bytes.as_ptr(),
        text_bytes_len: owner.text_bytes.len() as u32,
        _owner: Box::into_raw(owner) as *mut c_void,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_output_batch_free(batch: HmMerge3OutputBatch) {
    if !batch._owner.is_null() {
        let _ = Box::from_raw(batch._owner as *mut Merge3OutputOwner);
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_resolve_block(
    handle: *const HmMerge3Handle,
    block_index: u32,
    resolution: u32,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    u32::from(
        (*handle)
            .inner
            .resolve_block(block_index as usize, resolution_from_u32(resolution)),
    )
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_resolve_all_conflicts(
    handle: *const HmMerge3Handle,
    resolution: u32,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    (*handle)
        .inner
        .resolve_all_unresolved_conflicts(resolution_from_u32(resolution))
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_set_block_custom_text(
    handle: *const HmMerge3Handle,
    block_index: u32,
    text: *const c_char,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let txt = from_c_str(text).unwrap_or_default();
    u32::from((*handle).inner.set_block_custom_text(block_index as usize, &txt))
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_edit_output_line(
    handle: *const HmMerge3Handle,
    output_line: u32,
    new_line_text: *const c_char,
) -> u32 {
    if handle.is_null() {
        return 0;
    }
    let txt = from_c_str(new_line_text).unwrap_or_default();
    u32::from((*handle).inner.edit_output_line(output_line as usize, &txt))
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_undo(handle: *const HmMerge3Handle) -> u32 {
    if handle.is_null() {
        return 0;
    }
    u32::from((*handle).inner.undo())
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_redo(handle: *const HmMerge3Handle) -> u32 {
    if handle.is_null() {
        return 0;
    }
    u32::from((*handle).inner.redo())
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_get_full_output(handle: *const HmMerge3Handle) -> *mut c_char {
    if handle.is_null() {
        return to_c_string("");
    }
    to_c_string(&(*handle).inner.full_output_text())
}

#[no_mangle]
pub unsafe extern "C" fn hm_merge3_save(
    handle: *const HmMerge3Handle,
    override_path: *const c_char,
    backup_policy: u32,
    allow_unresolved: u32,
) -> HmSaveResult {
    if handle.is_null() {
        return HmSaveResult {
            ok: 0,
            message: to_c_string("invalid merge3 handle"),
        };
    }
    let ov = from_c_str(override_path).filter(|s| !s.is_empty());
    let mode = match backup_policy {
        1 => BackupMode::BakFile,
        2 => BackupMode::None,
        _ => BackupMode::None, // Trash is moved by Swift NSFileManager before atomic write
    };
    match (*handle)
        .inner
        .save_output(ov.as_deref().map(Path::new), mode, allow_unresolved != 0)
    {
        Ok(saved_path) => HmSaveResult {
            ok: 1,
            message: to_c_string(&saved_path),
        },
        Err(msg) => HmSaveResult {
            ok: 0,
            message: to_c_string(&msg),
        },
    }
}
