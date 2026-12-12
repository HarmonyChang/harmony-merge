use std::collections::HashSet;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::Path;

use crate::cabi::{hm_string_free, HmSaveResult};
use crate::dir_diff::{
    atomic_copy_single_entry, build_dry_run_plan, compare_directories, DirCompareOptions,
    DirCompareStrategy, DirDiffResult, DirSyncMode,
};
use crate::ignore::IgnoreOptions;

#[repr(C)]
pub struct HmDirDiffHandle {
    result: DirDiffResult,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct HmDirSummary {
    pub total_files: u32,
    pub different_count: u32,
    pub left_only_count: u32,
    pub right_only_count: u32,
    pub equal_count: u32,
    pub ignored_text_equal_count: u32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct HmDirEntryMeta {
    pub rel_path_offset: u32,
    pub rel_path_len: u32,
    pub left_path_offset: u32,
    pub left_path_len: u32,
    pub right_path_offset: u32,
    pub right_path_len: u32,
    pub status: u32,
    pub flags: u32, // bit 0: has_left, bit 1: has_right, bit 2: is_symlink, bit 3: case_mismatch
    pub left_size: u64,
    pub left_mtime_secs: u64,
    pub right_size: u64,
    pub right_mtime_secs: u64,
}

#[repr(C)]
pub struct HmDirEntryBatch {
    pub entries: *const HmDirEntryMeta,
    pub entry_count: u32,
    pub text_bytes: *const u8,
    pub text_bytes_len: u32,
    _owner: *mut DirEntryBatchOwner,
}

struct DirEntryBatchOwner {
    _entries: Vec<HmDirEntryMeta>,
    _text: Vec<u8>,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct HmDryRunActionMeta {
    pub kind: u32, // 1=Create, 2=Overwrite, 3=Delete
    pub is_symlink: u32,
    pub rel_path_offset: u32,
    pub rel_path_len: u32,
    pub source_offset: u32,
    pub source_len: u32,
    pub target_offset: u32,
    pub target_len: u32,
    pub size_bytes: u64,
}

#[repr(C)]
pub struct HmDryRunPlan {
    pub mode: u32,
    pub create_count: u32,
    pub overwrite_count: u32,
    pub delete_count: u32,
    pub actions: *const HmDryRunActionMeta,
    pub action_count: u32,
    pub text_bytes: *const u8,
    pub text_bytes_len: u32,
    _owner: *mut DryRunPlanOwner,
}

struct DryRunPlanOwner {
    _actions: Vec<HmDryRunActionMeta>,
    _text: Vec<u8>,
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
pub unsafe extern "C" fn hm_dir_compare(
    left_root: *const c_char,
    right_root: *const c_char,
    strategy: u32,
    recursive: u32,
    respect_gitignore: u32,
    exclude_globs_newline: *const c_char,
    ignore_ws_for_text: u32,
) -> *mut HmDirDiffHandle {
    let Some(lr) = from_c_str(left_root) else {
        return std::ptr::null_mut();
    };
    let Some(rr) = from_c_str(right_root) else {
        return std::ptr::null_mut();
    };

    let exclude_globs: Vec<String> = match from_c_str(exclude_globs_newline) {
        Some(raw) => raw
            .lines()
            .map(|l| l.trim().to_string())
            .filter(|l| !l.is_empty())
            .collect(),
        None => crate::dir_diff::DEFAULT_DIR_IGNORES
            .iter()
            .map(|s| s.to_string())
            .collect(),
    };

    let opts = DirCompareOptions {
        strategy: DirCompareStrategy::from_u32(strategy),
        recursive: recursive != 0,
        respect_gitignore: respect_gitignore != 0,
        exclude_globs,
        text_ignore: IgnoreOptions {
            ignore_line_endings: true,
            ignore_all_whitespace: ignore_ws_for_text != 0,
            ..Default::default()
        },
    };

    match compare_directories(lr, rr, &opts) {
        Ok(result) => Box::into_raw(Box::new(HmDirDiffHandle { result })),
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_dir_diff_free(handle: *mut HmDirDiffHandle) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_dir_diff_summary(handle: *const HmDirDiffHandle) -> HmDirSummary {
    if handle.is_null() {
        return HmDirSummary {
            total_files: 0,
            different_count: 0,
            left_only_count: 0,
            right_only_count: 0,
            equal_count: 0,
            ignored_text_equal_count: 0,
        };
    }
    let r = &(*handle).result;
    HmDirSummary {
        total_files: r.total_files,
        different_count: r.different_count,
        left_only_count: r.left_only_count,
        right_only_count: r.right_only_count,
        equal_count: r.equal_count,
        ignored_text_equal_count: r.ignored_text_equal_count,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_dir_diff_export_entries(
    handle: *const HmDirDiffHandle,
) -> HmDirEntryBatch {
    if handle.is_null() {
        return HmDirEntryBatch {
            entries: std::ptr::null(),
            entry_count: 0,
            text_bytes: std::ptr::null(),
            text_bytes_len: 0,
            _owner: std::ptr::null_mut(),
        };
    }
    let src = &(*handle).result.entries;
    let mut entries = Vec::with_capacity(src.len());
    let mut text = Vec::with_capacity(src.len() * 128);

    for e in src {
        let rel_off = text.len() as u32;
        text.extend_from_slice(e.rel_path.as_bytes());
        let rel_len = e.rel_path.len() as u32;

        let (l_off, l_len) = if let Some(ref lp) = e.left_abs_path {
            let off = text.len() as u32;
            text.extend_from_slice(lp.as_bytes());
            (off, lp.len() as u32)
        } else {
            (0, 0)
        };

        let (r_off, r_len) = if let Some(ref rp) = e.right_abs_path {
            let off = text.len() as u32;
            text.extend_from_slice(rp.as_bytes());
            (off, rp.len() as u32)
        } else {
            (0, 0)
        };

        let mut flags = 0u32;
        if e.has_left {
            flags |= 1 << 0;
        }
        if e.has_right {
            flags |= 1 << 1;
        }
        if e.is_symlink {
            flags |= 1 << 2;
        }
        if e.case_mismatch {
            flags |= 1 << 3;
        }

        entries.push(HmDirEntryMeta {
            rel_path_offset: rel_off,
            rel_path_len: rel_len,
            left_path_offset: l_off,
            left_path_len: l_len,
            right_path_offset: r_off,
            right_path_len: r_len,
            status: e.status as u32,
            flags,
            left_size: e.left_size,
            left_mtime_secs: e.left_mtime_secs,
            right_size: e.right_size,
            right_mtime_secs: e.right_mtime_secs,
        });
    }

    let owner = Box::new(DirEntryBatchOwner {
        _entries: entries,
        _text: text,
    });
    HmDirEntryBatch {
        entries: owner._entries.as_ptr(),
        entry_count: owner._entries.len() as u32,
        text_bytes: owner._text.as_ptr(),
        text_bytes_len: owner._text.len() as u32,
        _owner: Box::into_raw(owner),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_dir_entry_batch_free(batch: HmDirEntryBatch) {
    if !batch._owner.is_null() {
        drop(Box::from_raw(batch._owner));
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_dir_build_dry_run(
    handle: *const HmDirDiffHandle,
    selected_rel_paths_newline: *const c_char,
    sync_mode: u32,
) -> HmDryRunPlan {
    if handle.is_null() {
        return HmDryRunPlan {
            mode: sync_mode,
            create_count: 0,
            overwrite_count: 0,
            delete_count: 0,
            actions: std::ptr::null(),
            action_count: 0,
            text_bytes: std::ptr::null(),
            text_bytes_len: 0,
            _owner: std::ptr::null_mut(),
        };
    }

    let filter: Option<HashSet<String>> = from_c_str(selected_rel_paths_newline).map(|raw| {
        raw.lines()
            .filter(|l| !l.is_empty())
            .map(|l| l.to_string())
            .collect()
    });

    let plan = build_dry_run_plan(
        &(*handle).result,
        filter.as_ref(),
        DirSyncMode::from_u32(sync_mode),
    );

    let mut actions = Vec::with_capacity(plan.actions.len());
    let mut text = Vec::with_capacity(plan.actions.len() * 128);
    for a in &plan.actions {
        let rel_off = text.len() as u32;
        text.extend_from_slice(a.rel_path.as_bytes());
        let src_off = text.len() as u32;
        text.extend_from_slice(a.source_path.as_bytes());
        let tgt_off = text.len() as u32;
        text.extend_from_slice(a.target_path.as_bytes());

        actions.push(HmDryRunActionMeta {
            kind: a.kind as u32,
            is_symlink: a.is_symlink as u32,
            rel_path_offset: rel_off,
            rel_path_len: a.rel_path.len() as u32,
            source_offset: src_off,
            source_len: a.source_path.len() as u32,
            target_offset: tgt_off,
            target_len: a.target_path.len() as u32,
            size_bytes: a.size_bytes,
        });
    }

    let owner = Box::new(DryRunPlanOwner {
        _actions: actions,
        _text: text,
    });
    HmDryRunPlan {
        mode: plan.mode as u32,
        create_count: plan.create_count,
        overwrite_count: plan.overwrite_count,
        delete_count: plan.delete_count,
        actions: owner._actions.as_ptr(),
        action_count: owner._actions.len() as u32,
        text_bytes: owner._text.as_ptr(),
        text_bytes_len: owner._text.len() as u32,
        _owner: Box::into_raw(owner),
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_dir_dry_run_free(plan: HmDryRunPlan) {
    if !plan._owner.is_null() {
        drop(Box::from_raw(plan._owner));
    }
}

#[no_mangle]
pub unsafe extern "C" fn hm_dir_atomic_copy(
    source_path: *const c_char,
    target_path: *const c_char,
) -> HmSaveResult {
    let Some(src) = from_c_str(source_path) else {
        return HmSaveResult {
            ok: 0,
            message: to_c_string("invalid source path"),
        };
    };
    let Some(tgt) = from_c_str(target_path) else {
        return HmSaveResult {
            ok: 0,
            message: to_c_string("invalid target path"),
        };
    };
    let _ = hm_string_free;
    match atomic_copy_single_entry(Path::new(&src), Path::new(&tgt)) {
        Ok(()) => HmSaveResult {
            ok: 1,
            message: to_c_string(&tgt),
        },
        Err(err) => HmSaveResult {
            ok: 0,
            message: to_c_string(&err.to_string()),
        },
    }
}
