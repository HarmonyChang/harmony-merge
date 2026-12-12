use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use encoding_rs::{Encoding, UTF_8};

use crate::buffer::TextBuffer;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum BackupMode {
    None = 0,
    BakFile = 1,
    /// Swift copies the original file to macOS Trash before invoking atomic write,
    /// so Rust leaves backup handling to the caller and still guarantees atomic temp+rename rollback.
    HandledByCallerTrash = 2,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileSnapshotMeta {
    pub path: PathBuf,
    pub mtime_secs: u64,
    pub mtime_nanos: u32,
    pub file_size: u64,
    pub blake3_hash: [u8; 32],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExternalChangeInfo {
    pub changed: bool,
    pub exists_on_disk: bool,
    pub current_mtime_secs: u64,
    pub current_file_size: u64,
}

pub fn snapshot_file_meta(path: impl AsRef<Path>) -> std::io::Result<FileSnapshotMeta> {
    let path_buf = path.as_ref().to_path_buf();
    let meta = fs::metadata(&path_buf)?;
    let (mtime_secs, mtime_nanos) = system_time_parts(meta.modified().ok());
    let bytes = fs::read(&path_buf)?;
    let hash = *blake3::hash(&bytes).as_bytes();
    Ok(FileSnapshotMeta {
        path: path_buf,
        mtime_secs,
        mtime_nanos,
        file_size: meta.len(),
        blake3_hash: hash,
    })
}

pub fn check_external_change(baseline: &FileSnapshotMeta) -> ExternalChangeInfo {
    let Ok(meta) = fs::metadata(&baseline.path) else {
        return ExternalChangeInfo {
            changed: true,
            exists_on_disk: false,
            current_mtime_secs: 0,
            current_file_size: 0,
        };
    };
    let (secs, nanos) = system_time_parts(meta.modified().ok());
    let size = meta.len();
    if secs == baseline.mtime_secs && nanos == baseline.mtime_nanos && size == baseline.file_size {
        return ExternalChangeInfo {
            changed: false,
            exists_on_disk: true,
            current_mtime_secs: secs,
            current_file_size: size,
        };
    }
    // Verify with content hash so harmless touch/git-stat without content change doesn't false-alarm.
    let changed = match fs::read(&baseline.path) {
        Ok(bytes) => *blake3::hash(&bytes).as_bytes() != baseline.blake3_hash,
        Err(_) => true,
    };
    ExternalChangeInfo {
        changed,
        exists_on_disk: true,
        current_mtime_secs: secs,
        current_file_size: size,
    }
}

/// Encode `buffer` back into its original character encoding + BOM, write to a sibling temporary
/// file with fsync + preserved permissions, optionally create `.bak`, and atomically `rename`.
/// If any step fails before rename, the temporary file is removed and the original file stays intact.
pub fn atomic_save_buffer(
    buffer: &TextBuffer,
    target_path: impl AsRef<Path>,
    backup_mode: BackupMode,
) -> std::io::Result<FileSnapshotMeta> {
    let target = target_path.as_ref();
    let parent = target.parent().unwrap_or_else(|| Path::new("."));
    let file_name = target
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("unnamed");

    let encoded_bytes = encode_buffer_bytes(buffer);
    let existing_perms = fs::metadata(target).ok().map(|m| m.permissions());

    // Create unique hidden sibling temp file so rename stays on the same filesystem (atomic on APFS).
    let nonce = system_time_parts(Some(SystemTime::now())).1;
    let tmp_name = format!(".{file_name}.harmony-tmp-{}-{nonce}", std::process::id());
    let tmp_path = parent.join(tmp_name);

    let write_res = (|| -> std::io::Result<()> {
        let mut f = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&tmp_path)?;
        f.write_all(&encoded_bytes)?;
        f.sync_all()?;
        if let Some(perms) = existing_perms {
            fs::set_permissions(&tmp_path, perms)?;
        }
        Ok(())
    })();

    if let Err(e) = write_res {
        let _ = fs::remove_file(&tmp_path);
        return Err(e);
    }

    if backup_mode == BackupMode::BakFile && target.exists() {
        let mut bak_os = target.as_os_str().to_os_string();
        bak_os.push(".bak");
        let bak_path = PathBuf::from(bak_os);
        if let Err(e) = fs::copy(target, &bak_path) {
            let _ = fs::remove_file(&tmp_path);
            return Err(e);
        }
    }

    if let Err(e) = fs::rename(&tmp_path, target) {
        let _ = fs::remove_file(&tmp_path);
        return Err(e);
    }

    snapshot_file_meta(target)
}

pub fn encode_buffer_bytes(buffer: &TextBuffer) -> Vec<u8> {
    let text = buffer.full_text();
    let mut out = Vec::with_capacity(text.len() + 4);
    let enc_label = buffer.encoding_name.as_str();

    if enc_label.eq_ignore_ascii_case("UTF-16LE") {
        if buffer.has_bom {
            out.extend_from_slice(&[0xFF, 0xFE]);
        }
        for cu in text.encode_utf16() {
            out.extend_from_slice(&cu.to_le_bytes());
        }
        return out;
    }
    if enc_label.eq_ignore_ascii_case("UTF-16BE") {
        if buffer.has_bom {
            out.extend_from_slice(&[0xFE, 0xFF]);
        }
        for cu in text.encode_utf16() {
            out.extend_from_slice(&cu.to_be_bytes());
        }
        return out;
    }

    let encoding = Encoding::for_label(enc_label.as_bytes()).unwrap_or(UTF_8);
    if encoding == UTF_8 {
        if buffer.has_bom {
            out.extend_from_slice(&[0xEF, 0xBB, 0xBF]);
        }
        out.extend_from_slice(text.as_bytes());
        return out;
    }

    let (cow, _, _) = encoding.encode(&text);
    out.extend_from_slice(&cow);
    out
}

fn system_time_parts(t: Option<SystemTime>) -> (u64, u32) {
    match t.and_then(|st| st.duration_since(UNIX_EPOCH).ok()) {
        Some(d) => (d.as_secs(), d.subsec_nanos()),
        None => (0, 0),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn atomic_save_preserves_permissions_creates_bak_and_detects_external_edits() {
        let dir = std::env::temp_dir().join(format!("hm_io_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let file_path = dir.join("sample.txt");

        fs::write(&file_path, "v1\n").unwrap();
        fs::set_permissions(&file_path, fs::Permissions::from_mode(0o640)).unwrap();

        let snap1 = snapshot_file_meta(&file_path).unwrap();
        assert!(!check_external_change(&snap1).changed);

        // Save new content with .bak backup
        let buf = TextBuffer::from_str("v2\nupdated\n");
        let snap2 = atomic_save_buffer(&buf, &file_path, BackupMode::BakFile).unwrap();
        assert_eq!(fs::read_to_string(&file_path).unwrap(), "v2\nupdated\n");
        assert_eq!(fs::read_to_string(dir.join("sample.txt.bak")).unwrap(), "v1\n");
        assert_eq!(fs::metadata(&file_path).unwrap().permissions().mode() & 0o777, 0o640);
        assert!(!check_external_change(&snap2).changed);

        // External modification detection
        fs::write(&file_path, "external change\n").unwrap();
        assert!(check_external_change(&snap2).changed);

        let _ = fs::remove_dir_all(&dir);
    }
}
