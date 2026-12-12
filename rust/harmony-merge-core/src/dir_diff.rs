use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use globset::{Glob, GlobSet, GlobSetBuilder};
use ignore::WalkBuilder;
use unicode_normalization::UnicodeNormalization;

use crate::buffer::TextBuffer;
use crate::diff_engine::{compute_line_diff, DiffAlgorithmChoice};
use crate::ignore::{CompiledIgnoreRules, IgnoreOptions};

pub const DEFAULT_DIR_IGNORES: &[&str] = &[
    "node_modules",
    "target",
    ".git",
    ".idea",
    "__pycache__",
    ".DS_Store",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum DirCompareStrategy {
    SizeAndMtime = 0,
    ContentHash = 1,
    TextIgnoreRules = 2,
}

impl DirCompareStrategy {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => DirCompareStrategy::ContentHash,
            2 => DirCompareStrategy::TextIgnoreRules,
            _ => DirCompareStrategy::SizeAndMtime,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum DirEntryStatus {
    Equal = 0,
    Different = 1,
    LeftOnly = 2,
    RightOnly = 3,
    /// Bytes differ, but active text ignore rules (e.g. whitespace / CRLF) report 0 text diffs (SPEC 2.3).
    TextIgnoredEqual = 4,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum DirSyncMode {
    LeftToRightIncremental = 0,
    LeftToRightMirror = 1,
    RightToLeftIncremental = 2,
    RightToLeftMirror = 3,
}

impl DirSyncMode {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => DirSyncMode::LeftToRightMirror,
            2 => DirSyncMode::RightToLeftIncremental,
            3 => DirSyncMode::RightToLeftMirror,
            _ => DirSyncMode::LeftToRightIncremental,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum SyncOpKind {
    Create = 1,
    Overwrite = 2,
    Delete = 3,
}

#[derive(Debug, Clone)]
pub struct DirCompareOptions {
    pub strategy: DirCompareStrategy,
    pub recursive: bool,
    pub respect_gitignore: bool,
    pub exclude_globs: Vec<String>,
    pub text_ignore: IgnoreOptions,
}

impl Default for DirCompareOptions {
    fn default() -> Self {
        Self {
            strategy: DirCompareStrategy::SizeAndMtime,
            recursive: true,
            respect_gitignore: true,
            exclude_globs: DEFAULT_DIR_IGNORES.iter().map(|s| s.to_string()).collect(),
            text_ignore: IgnoreOptions {
                ignore_line_endings: true,
                ..Default::default()
            },
        }
    }
}

#[derive(Debug, Clone)]
struct ScannedFile {
    abs_path: PathBuf,
    size: u64,
    mtime_secs: u64,
    is_symlink: bool,
    symlink_target: Option<String>,
}

/// Flat row representing a compared file or symlink (NFC-normalized relative path).
#[derive(Debug, Clone)]
pub struct DirFileComparison {
    pub rel_path: String,
    pub left_abs_path: Option<String>,
    pub right_abs_path: Option<String>,
    pub status: DirEntryStatus,
    pub left_size: u64,
    pub left_mtime_secs: u64,
    pub right_size: u64,
    pub right_mtime_secs: u64,
    pub has_left: bool,
    pub has_right: bool,
    pub is_symlink: bool,
    pub case_mismatch: bool,
    pub symlink_target_left: Option<String>,
    pub symlink_target_right: Option<String>,
}

#[derive(Debug, Clone)]
pub struct DirDiffResult {
    pub left_root: String,
    pub right_root: String,
    pub entries: Vec<DirFileComparison>,
    pub total_files: u32,
    pub different_count: u32,
    pub left_only_count: u32,
    pub right_only_count: u32,
    pub equal_count: u32,
    pub ignored_text_equal_count: u32,
}

#[derive(Debug, Clone)]
pub struct DryRunAction {
    pub kind: SyncOpKind,
    pub rel_path: String,
    pub source_path: String,
    pub target_path: String,
    pub size_bytes: u64,
    pub is_symlink: bool,
}

#[derive(Debug, Clone)]
pub struct DryRunPlan {
    pub mode: DirSyncMode,
    pub actions: Vec<DryRunAction>,
    pub create_count: u32,
    pub overwrite_count: u32,
    pub delete_count: u32,
}

#[derive(Debug, Clone)]
pub struct SyncActionOutcome {
    pub ok: bool,
    pub message: String,
}

/// Parallel scan of one directory root using `ignore::WalkBuilder` (native `.gitignore` support,
/// symlinks NOT followed, Unicode NFC key normalization).
fn scan_directory_root(root: &Path, options: &DirCompareOptions) -> std::io::Result<BTreeMap<String, ScannedFile>> {
    let glob_set = build_glob_set(&options.exclude_globs);
    let mut builder = WalkBuilder::new(root);
    builder
        .hidden(false)
        .follow_links(false)
        .git_ignore(options.respect_gitignore)
        .git_global(options.respect_gitignore)
        .git_exclude(options.respect_gitignore)
        .parents(options.respect_gitignore)
        .require_git(false);

    if !options.recursive {
        builder.max_depth(Some(1));
    }

    let collected: Mutex<BTreeMap<String, ScannedFile>> = Mutex::new(BTreeMap::new());
    let root_buf = root.to_path_buf();

    builder.build_parallel().run(|| {
        let collected = &collected;
        let glob_set = &glob_set;
        let root_buf = &root_buf;
        Box::new(move |entry_res| {
            let Ok(entry) = entry_res else {
                return ignore::WalkState::Continue;
            };
            if entry.depth() == 0 {
                return ignore::WalkState::Continue;
            }
            let path = entry.path();
            let Ok(rel) = path.strip_prefix(root_buf) else {
                return ignore::WalkState::Continue;
            };
            let raw_rel = rel.to_string_lossy().replace('\\', "/");

            // Check custom / preset exclude globs against both relative path and file name
            if let Some(gs) = glob_set.as_ref() {
                let file_name = path
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("");
                if gs.is_match(&raw_rel) || gs.is_match(file_name) {
                    return ignore::WalkState::Skip;
                }
            }

            let Ok(meta) = fs::symlink_metadata(path) else {
                return ignore::WalkState::Continue;
            };
            let ft = meta.file_type();
            if ft.is_dir() {
                return ignore::WalkState::Continue;
            }

            let is_symlink = ft.is_symlink();
            let symlink_target = if is_symlink {
                fs::read_link(path)
                    .ok()
                    .map(|p| p.to_string_lossy().to_string())
            } else {
                None
            };
            let size = if is_symlink { 0 } else { meta.len() };
            let mtime_secs = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map_or(0, |d| d.as_secs());

            // Unicode NFC normalization key (SPEC 2.3: prevents macOS NFD vs Linux/Git NFC mismatches)
            let nfc_key: String = raw_rel.nfc().collect();
            let item = ScannedFile {
                abs_path: path.to_path_buf(),
                size,
                mtime_secs,
                is_symlink,
                symlink_target,
            };
            if let Ok(mut map) = collected.lock() {
                map.insert(nfc_key, item);
            }
            ignore::WalkState::Continue
        })
    });

    Ok(collected.into_inner().unwrap())
}

fn build_glob_set(patterns: &[String]) -> Option<GlobSet> {
    let mut b = GlobSetBuilder::new();
    let mut added = false;
    for raw in patterns {
        let p = raw.trim();
        if p.is_empty() {
            continue;
        }
        if let Ok(g) = Glob::new(p) {
            b.add(g);
            added = true;
        }
        // Also match nested occurrences of directory names like "node_modules" -> "**/node_modules"
        if !p.contains('/') && !p.contains('*') {
            if let Ok(g2) = Glob::new(&format!("**/{p}")) {
                b.add(g2);
                added = true;
            }
        }
    }
    if added {
        b.build().ok()
    } else {
        None
    }
}

/// Compare two directories with parallel scanning, NFC normalization, APFS case-mismatch flagging,
/// symlink target comparison, and tiered Size+Mtime / blake3 / TextIgnoreRules comparison.
pub fn compare_directories(
    left_root: impl AsRef<Path>,
    right_root: impl AsRef<Path>,
    options: &DirCompareOptions,
) -> std::io::Result<DirDiffResult> {
    let left_path = left_root.as_ref();
    let right_path = right_root.as_ref();

    let left_map = scan_directory_root(left_path, options)?;
    let right_map = scan_directory_root(right_path, options)?;

    // Build case-folded lookup on right side to surface APFS case-only mismatches (e.g. ReadMe.md vs README.md)
    let mut right_lower_lookup: BTreeMap<String, String> = BTreeMap::new();
    for k in right_map.keys() {
        right_lower_lookup.insert(k.to_lowercase(), k.clone());
    }

    let compiled_text_rules = if options.strategy == DirCompareStrategy::TextIgnoreRules {
        CompiledIgnoreRules::new(options.text_ignore.clone()).ok()
    } else {
        None
    };

    let mut all_keys: BTreeMap<String, (Option<&ScannedFile>, Option<&ScannedFile>, bool)> =
        BTreeMap::new();
    let mut matched_right_keys = std::collections::HashSet::new();

    for (lk, lf) in &left_map {
        if let Some(rf) = right_map.get(lk) {
            matched_right_keys.insert(lk.clone());
            all_keys.insert(lk.clone(), (Some(lf), Some(rf), false));
        } else if let Some(rk) = right_lower_lookup.get(&lk.to_lowercase()) {
            if !left_map.contains_key(rk) {
                matched_right_keys.insert(rk.clone());
                let rf = right_map.get(rk);
                all_keys.insert(lk.clone(), (Some(lf), rf, true));
            } else {
                all_keys.insert(lk.clone(), (Some(lf), None, false));
            }
        } else {
            all_keys.insert(lk.clone(), (Some(lf), None, false));
        }
    }

    for (rk, rf) in &right_map {
        if !matched_right_keys.contains(rk) {
            all_keys.insert(rk.clone(), (None, Some(rf), false));
        }
    }

    let mut entries = Vec::with_capacity(all_keys.len());
    let mut different_count = 0u32;
    let mut left_only_count = 0u32;
    let mut right_only_count = 0u32;
    let mut equal_count = 0u32;
    let mut ignored_text_equal_count = 0u32;

    for (rel_path, (l_opt, r_opt, case_mismatch)) in all_keys {
        match (l_opt, r_opt) {
            (Some(l), Some(r)) => {
                let status = compare_matched_files(l, r, options.strategy, compiled_text_rules.as_ref());
                match status {
                    DirEntryStatus::Equal => equal_count += 1,
                    DirEntryStatus::TextIgnoredEqual => ignored_text_equal_count += 1,
                    DirEntryStatus::Different => different_count += 1,
                    _ => {}
                }
                entries.push(DirFileComparison {
                    rel_path,
                    left_abs_path: Some(l.abs_path.to_string_lossy().to_string()),
                    right_abs_path: Some(r.abs_path.to_string_lossy().to_string()),
                    status,
                    left_size: l.size,
                    left_mtime_secs: l.mtime_secs,
                    right_size: r.size,
                    right_mtime_secs: r.mtime_secs,
                    has_left: true,
                    has_right: true,
                    is_symlink: l.is_symlink || r.is_symlink,
                    case_mismatch,
                    symlink_target_left: l.symlink_target.clone(),
                    symlink_target_right: r.symlink_target.clone(),
                });
            }
            (Some(l), None) => {
                left_only_count += 1;
                entries.push(DirFileComparison {
                    rel_path,
                    left_abs_path: Some(l.abs_path.to_string_lossy().to_string()),
                    right_abs_path: None,
                    status: DirEntryStatus::LeftOnly,
                    left_size: l.size,
                    left_mtime_secs: l.mtime_secs,
                    right_size: 0,
                    right_mtime_secs: 0,
                    has_left: true,
                    has_right: false,
                    is_symlink: l.is_symlink,
                    case_mismatch: false,
                    symlink_target_left: l.symlink_target.clone(),
                    symlink_target_right: None,
                });
            }
            (None, Some(r)) => {
                right_only_count += 1;
                entries.push(DirFileComparison {
                    rel_path,
                    left_abs_path: None,
                    right_abs_path: Some(r.abs_path.to_string_lossy().to_string()),
                    status: DirEntryStatus::RightOnly,
                    left_size: 0,
                    left_mtime_secs: 0,
                    right_size: r.size,
                    right_mtime_secs: r.mtime_secs,
                    has_left: false,
                    has_right: true,
                    is_symlink: r.is_symlink,
                    case_mismatch: false,
                    symlink_target_left: None,
                    symlink_target_right: r.symlink_target.clone(),
                });
            }
            (None, None) => {}
        }
    }

    Ok(DirDiffResult {
        left_root: left_path.to_string_lossy().to_string(),
        right_root: right_path.to_string_lossy().to_string(),
        total_files: entries.len() as u32,
        entries,
        different_count,
        left_only_count,
        right_only_count,
        equal_count,
        ignored_text_equal_count,
    })
}

fn compare_matched_files(
    l: &ScannedFile,
    r: &ScannedFile,
    strategy: DirCompareStrategy,
    text_rules: Option<&CompiledIgnoreRules>,
) -> DirEntryStatus {
    if l.is_symlink || r.is_symlink {
        if l.is_symlink && r.is_symlink && l.symlink_target == r.symlink_target {
            return DirEntryStatus::Equal;
        }
        return DirEntryStatus::Different;
    }

    match strategy {
        DirCompareStrategy::SizeAndMtime => {
            if l.size == r.size && l.mtime_secs.abs_diff(r.mtime_secs) <= 1 {
                DirEntryStatus::Equal
            } else {
                DirEntryStatus::Different
            }
        }
        DirCompareStrategy::ContentHash => {
            if l.size != r.size {
                return DirEntryStatus::Different;
            }
            match (blake3_file(&l.abs_path), blake3_file(&r.abs_path)) {
                (Ok(h1), Ok(h2)) if h1 == h2 => DirEntryStatus::Equal,
                _ => DirEntryStatus::Different,
            }
        }
        DirCompareStrategy::TextIgnoreRules => {
            // Fast path: identical byte hash => Equal
            if l.size == r.size {
                if let (Ok(h1), Ok(h2)) = (blake3_file(&l.abs_path), blake3_file(&r.abs_path)) {
                    if h1 == h2 {
                        return DirEntryStatus::Equal;
                    }
                }
            }
            // Secondary text-level check under active ignore rules (cap at 5 MB per file)
            if l.size <= 5 * 1024 * 1024 && r.size <= 5 * 1024 * 1024 {
                if let (Some(rules), Ok(lb), Ok(rb)) = (
                    text_rules,
                    TextBuffer::from_file(&l.abs_path),
                    TextBuffer::from_file(&r.abs_path),
                ) {
                    if !lb.is_binary && !rb.is_binary {
                        if let Some(diff) =
                            compute_line_diff(&lb, &rb, DiffAlgorithmChoice::Histogram, rules, None)
                        {
                            if diff.hunks.is_empty() {
                                return DirEntryStatus::TextIgnoredEqual;
                            }
                        }
                    }
                }
            }
            DirEntryStatus::Different
        }
    }
}

fn blake3_file(path: &Path) -> std::io::Result<blake3::Hash> {
    let mut file = File::open(path)?;
    let mut hasher = blake3::Hasher::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hasher.finalize())
}

/// Generate a complete Dry Run sync preview plan for the selected relative paths (SPEC 2.3).
pub fn build_dry_run_plan(
    result: &DirDiffResult,
    selected_rel_paths: Option<&std::collections::HashSet<String>>,
    mode: DirSyncMode,
) -> DryRunPlan {
    let mut actions = Vec::new();
    let mut create_count = 0u32;
    let mut overwrite_count = 0u32;
    let mut delete_count = 0u32;

    let left_root = Path::new(&result.left_root);
    let right_root = Path::new(&result.right_root);

    for entry in &result.entries {
        if let Some(filter) = selected_rel_paths {
            if !filter.contains(&entry.rel_path) {
                continue;
            }
        }
        match mode {
            DirSyncMode::LeftToRightIncremental => match entry.status {
                DirEntryStatus::LeftOnly => {
                    create_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Create,
                        rel_path: entry.rel_path.clone(),
                        source_path: entry.left_abs_path.clone().unwrap_or_default(),
                        target_path: right_root.join(&entry.rel_path).to_string_lossy().to_string(),
                        size_bytes: entry.left_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                DirEntryStatus::Different | DirEntryStatus::TextIgnoredEqual => {
                    overwrite_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Overwrite,
                        rel_path: entry.rel_path.clone(),
                        source_path: entry.left_abs_path.clone().unwrap_or_default(),
                        target_path: entry.right_abs_path.clone().unwrap_or_else(|| {
                            right_root.join(&entry.rel_path).to_string_lossy().to_string()
                        }),
                        size_bytes: entry.left_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                _ => {}
            },
            DirSyncMode::LeftToRightMirror => match entry.status {
                DirEntryStatus::LeftOnly => {
                    create_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Create,
                        rel_path: entry.rel_path.clone(),
                        source_path: entry.left_abs_path.clone().unwrap_or_default(),
                        target_path: right_root.join(&entry.rel_path).to_string_lossy().to_string(),
                        size_bytes: entry.left_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                DirEntryStatus::Different | DirEntryStatus::TextIgnoredEqual => {
                    overwrite_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Overwrite,
                        rel_path: entry.rel_path.clone(),
                        source_path: entry.left_abs_path.clone().unwrap_or_default(),
                        target_path: entry.right_abs_path.clone().unwrap_or_else(|| {
                            right_root.join(&entry.rel_path).to_string_lossy().to_string()
                        }),
                        size_bytes: entry.left_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                DirEntryStatus::RightOnly => {
                    delete_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Delete,
                        rel_path: entry.rel_path.clone(),
                        source_path: String::new(),
                        target_path: entry.right_abs_path.clone().unwrap_or_default(),
                        size_bytes: entry.right_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                DirEntryStatus::Equal => {}
            },
            DirSyncMode::RightToLeftIncremental => match entry.status {
                DirEntryStatus::RightOnly => {
                    create_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Create,
                        rel_path: entry.rel_path.clone(),
                        source_path: entry.right_abs_path.clone().unwrap_or_default(),
                        target_path: left_root.join(&entry.rel_path).to_string_lossy().to_string(),
                        size_bytes: entry.right_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                DirEntryStatus::Different | DirEntryStatus::TextIgnoredEqual => {
                    overwrite_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Overwrite,
                        rel_path: entry.rel_path.clone(),
                        source_path: entry.right_abs_path.clone().unwrap_or_default(),
                        target_path: entry.left_abs_path.clone().unwrap_or_else(|| {
                            left_root.join(&entry.rel_path).to_string_lossy().to_string()
                        }),
                        size_bytes: entry.right_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                _ => {}
            },
            DirSyncMode::RightToLeftMirror => match entry.status {
                DirEntryStatus::RightOnly => {
                    create_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Create,
                        rel_path: entry.rel_path.clone(),
                        source_path: entry.right_abs_path.clone().unwrap_or_default(),
                        target_path: left_root.join(&entry.rel_path).to_string_lossy().to_string(),
                        size_bytes: entry.right_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                DirEntryStatus::Different | DirEntryStatus::TextIgnoredEqual => {
                    overwrite_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Overwrite,
                        rel_path: entry.rel_path.clone(),
                        source_path: entry.right_abs_path.clone().unwrap_or_default(),
                        target_path: entry.left_abs_path.clone().unwrap_or_else(|| {
                            left_root.join(&entry.rel_path).to_string_lossy().to_string()
                        }),
                        size_bytes: entry.right_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                DirEntryStatus::LeftOnly => {
                    delete_count += 1;
                    actions.push(DryRunAction {
                        kind: SyncOpKind::Delete,
                        rel_path: entry.rel_path.clone(),
                        source_path: String::new(),
                        target_path: entry.left_abs_path.clone().unwrap_or_default(),
                        size_bytes: entry.left_size,
                        is_symlink: entry.is_symlink,
                    });
                }
                DirEntryStatus::Equal => {}
            },
        }
    }

    DryRunPlan {
        mode,
        actions,
        create_count,
        overwrite_count,
        delete_count,
    }
}

/// Atomically copy a single file or symlink from `source` to `target` (creating parent dirs,
/// preserving permissions, temp+fsync+rename for regular files, `symlink` for symlinks).
pub fn atomic_copy_single_entry(source: &Path, target: &Path) -> std::io::Result<()> {
    if let Some(parent) = target.parent() {
        fs::create_dir_all(parent)?;
    }

    let src_meta = fs::symlink_metadata(source)?;
    if src_meta.file_type().is_symlink() {
        let link_target = fs::read_link(source)?;
        let _ = fs::remove_file(target);
        #[cfg(unix)]
        std::os::unix::fs::symlink(link_target, target)?;
        return Ok(());
    }

    let parent = target.parent().unwrap_or_else(|| Path::new("."));
    let name = target
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("file");
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.subsec_nanos());
    let tmp_path = parent.join(format!(".{name}.hm-sync-{}-{nonce}", std::process::id()));

    let res = (|| -> std::io::Result<()> {
        let mut reader = File::open(source)?;
        let mut writer = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&tmp_path)?;
        let mut buf = [0u8; 64 * 1024];
        loop {
            let n = reader.read(&mut buf)?;
            if n == 0 {
                break;
            }
            writer.write_all(&buf[..n])?;
        }
        writer.sync_all()?;
        fs::set_permissions(&tmp_path, src_meta.permissions())?;
        Ok(())
    })();

    if let Err(e) = res {
        let _ = fs::remove_file(&tmp_path);
        return Err(e);
    }

    if let Err(e) = fs::rename(&tmp_path, target) {
        let _ = fs::remove_file(&tmp_path);
        return Err(e);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn compares_directories_with_nfc_gitignore_symlink_and_dry_run_mirror() {
        let root = std::env::temp_dir().join(format!("hm_dir_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let left = root.join("left");
        let right = root.join("right");
        fs::create_dir_all(left.join("src")).unwrap();
        fs::create_dir_all(right.join("src")).unwrap();
        fs::create_dir_all(left.join("node_modules/pkg")).unwrap();

        // Ignored by preset
        fs::write(left.join("node_modules/pkg/index.js"), "ignored").unwrap();
        fs::write(left.join(".DS_Store"), "junk").unwrap();

        // Different content
        fs::write(left.join("src/App.java"), "class App { int a = 1; }\n").unwrap();
        fs::write(right.join("src/App.java"), "class App { int a = 2; }\n").unwrap();

        // Identical
        fs::write(left.join("src/Same.java"), "same\n").unwrap();
        fs::write(right.join("src/Same.java"), "same\n").unwrap();

        // Left only & Right only (2 right-only)
        fs::write(left.join("src/Legacy.java"), "old\n").unwrap();
        fs::write(right.join("src/New1.java"), "new1\n").unwrap();
        fs::write(right.join("src/New2.java"), "new2\n").unwrap();

        // CRLF vs LF file for TextIgnoreRules check
        fs::write(left.join("src/LineEnd.txt"), "hello\r\nworld\r\n").unwrap();
        fs::write(right.join("src/LineEnd.txt"), "hello\nworld\n").unwrap();

        // Symlink (not followed)
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink("App.java", left.join("src/link.java")).unwrap();
            std::os::unix::fs::symlink("App.java", right.join("src/link.java")).unwrap();
        }

        // 1. ContentHash mode
        let mut opts = DirCompareOptions::default();
        opts.strategy = DirCompareStrategy::ContentHash;
        let res = compare_directories(&left, &right, &opts).unwrap();
        assert!(!res.entries.iter().any(|e| e.rel_path.contains("node_modules")));
        assert!(!res.entries.iter().any(|e| e.rel_path.contains(".DS_Store")));
        assert_eq!(res.different_count, 2); // App.java + LineEnd.txt
        assert_eq!(res.left_only_count, 1); // Legacy.java
        assert_eq!(res.right_only_count, 2); // New1.java + New2.java
        assert_eq!(res.equal_count, 2); // Same.java + link.java

        // Dry Run Left -> Right Mirror: Create 1, Overwrite 2, Delete 2 (matches 02-dir-diff-light.html!)
        let plan = build_dry_run_plan(&res, None, DirSyncMode::LeftToRightMirror);
        assert_eq!(plan.create_count, 1);
        assert_eq!(plan.overwrite_count, 2);
        assert_eq!(plan.delete_count, 2);

        // 2. TextIgnoreRules mode should classify LineEnd.txt as TextIgnoredEqual
        opts.strategy = DirCompareStrategy::TextIgnoreRules;
        let res_txt = compare_directories(&left, &right, &opts).unwrap();
        assert_eq!(res_txt.ignored_text_equal_count, 1);
        assert_eq!(res_txt.different_count, 1);

        // 3. Atomic copy creates target file cleanly
        let selected: HashSet<String> = ["src/Legacy.java".to_string()].into_iter().collect();
        let copy_plan = build_dry_run_plan(&res, Some(&selected), DirSyncMode::LeftToRightIncremental);
        assert_eq!(copy_plan.actions.len(), 1);
        atomic_copy_single_entry(
            Path::new(&copy_plan.actions[0].source_path),
            Path::new(&copy_plan.actions[0].target_path),
        )
        .unwrap();
        assert_eq!(fs::read_to_string(right.join("src/Legacy.java")).unwrap(), "old\n");

        let _ = fs::remove_dir_all(&root);
    }
}
