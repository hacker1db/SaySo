//! Atomic, owner-only (`0o600`) draft persistence for crash recovery.
//!
//! Pure safe Rust (`#[forbid(unsafe_code)]`).

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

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
    let pid = std::process::id();
    let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let tmp = folder.join(format!(".sayso-draft-{pid}-{seq}.tmp"));

    let mut opts = OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    opts.mode(0o600);

    let write_res = opts
        .open(&tmp)
        .and_then(|mut f| f.write_all(text.as_bytes()));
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

pub fn keep_interrupted(folder: &Path) {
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
            std::process::id(),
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

        let _ = fs::remove_dir_all(&dir);
    }
}
