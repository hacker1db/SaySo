//! Atomic, owner-only (`0o600`) draft persistence for crash recovery.
//!
//! Pure safe Rust (`#[forbid(unsafe_code)]`).

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

#[cfg(unix)]
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};

pub const LIVE_FILE: &str = "unfinished-dictation.txt";
pub const RECOVERED_FILE: &str = "recovered-dictation.txt";

static TMP_SEQ: AtomicU64 = AtomicU64::new(0);

fn live_path(folder: &Path) -> PathBuf {
    folder.join(LIVE_FILE)
}

fn recovered_path(folder: &Path) -> PathBuf {
    folder.join(RECOVERED_FILE)
}

fn read_non_empty(path: &Path) -> Option<String> {
    let text = fs::read_to_string(path).ok()?;
    if text.is_empty() {
        None
    } else {
        Some(text)
    }
}

/// Writes `text` atomically to `target` with `0o600` owner-only permissions from creation.
fn write_atomic_0600(folder: &Path, target: &Path, text: &str) -> bool {
    if fs::create_dir_all(folder).is_err() {
        return false;
    }
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let tmp = folder.join(format!(".sayso-draft-{stamp}-{seq}.tmp"));

    let mut opts = OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    opts.mode(0o600);

    let write_res = opts.open(&tmp).and_then(|mut f| {
        f.write_all(text.as_bytes())?;
        f.sync_all()
    });
    if write_res.is_err() {
        let _ = fs::remove_file(&tmp);
        return false;
    }

    #[cfg(unix)]
    {
        let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
    }

    if fs::rename(&tmp, target).is_err() {
        let _ = fs::remove_file(&tmp);
        return false;
    }
    true
}

/// The app saves the live draft from Swift (see Sources/Draft.swift); the tests here use this to set one up.
#[cfg(test)]
pub fn save(folder: &Path, text: &str) {
    if text.is_empty() {
        return;
    }
    let _ = write_atomic_0600(folder, &live_path(folder), text);
}

pub fn clear(folder: &Path) {
    let _ = fs::remove_file(live_path(folder));
}

pub fn recoverable(folder: &Path) -> Option<String> {
    read_non_empty(&recovered_path(folder))
}

pub fn clear_recoverable(folder: &Path) {
    let _ = fs::remove_file(recovered_path(folder));
}

fn remove_leftover_temps(folder: &Path) {
    let Ok(entries) = fs::read_dir(folder) else {
        return;
    };
    for entry in entries.flatten() {
        if let Some(name) = entry.file_name().to_str() {
            if name.starts_with(".sayso-draft-") && name.ends_with(".tmp") {
                let _ = fs::remove_file(entry.path());
            }
        }
    }
}

pub fn keep_interrupted(folder: &Path) {
    remove_leftover_temps(folder);
    let Some(interrupted) = read_non_empty(&live_path(folder)) else {
        return;
    };
    let combined = match recoverable(folder) {
        Some(prev) => format!("{prev}\n\n{interrupted}"),
        None => interrupted,
    };
    if write_atomic_0600(folder, &recovered_path(folder), &combined) {
        clear(folder);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crash_recovery_lifecycle() {
        let dir = std::env::temp_dir().join(format!(
            "sayso-core-draft-test-{}-{}",
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0),
            TMP_SEQ.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = fs::remove_dir_all(&dir);

        keep_interrupted(&dir);
        assert_eq!(recoverable(&dir), None);

        save(&dir, "lost in a crash");
        keep_interrupted(&dir);
        assert_eq!(recoverable(&dir).as_deref(), Some("lost in a crash"));
        assert!(!live_path(&dir).exists());

        clear(&dir);
        assert_eq!(recoverable(&dir).as_deref(), Some("lost in a crash"));

        save(&dir, "new dictation");
        assert_eq!(recoverable(&dir).as_deref(), Some("lost in a crash"));

        keep_interrupted(&dir);
        assert_eq!(
            recoverable(&dir).as_deref(),
            Some("lost in a crash\n\nnew dictation")
        );

        #[cfg(unix)]
        {
            let mode = fs::metadata(recovered_path(&dir))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(mode, 0o600);
        }

        clear_recoverable(&dir);
        assert_eq!(recoverable(&dir), None);

        // Leftover temp files from a crash between create and rename are cleaned up at launch.
        let orphan = dir.join(".sayso-draft-999-0.tmp");
        fs::write(&orphan, "stale transcript").unwrap();
        assert!(orphan.exists());
        keep_interrupted(&dir);
        assert!(!orphan.exists());

        let _ = fs::remove_dir_all(&dir);
    }
}
