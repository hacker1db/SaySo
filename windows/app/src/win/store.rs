//! Downloads the pinned model files and checks them.

use std::ffi::c_void;
use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;

use sayso_engine::model::{ModelFile, FILES, REVISION, RUNTIME};
use windows::core::{w, HSTRING, PCWSTR};
use windows::Win32::Foundation::{CloseHandle, GENERIC_READ, HANDLE};
use windows::Win32::Networking::WinHttp::*;
use windows::Win32::Security::Cryptography::*;
use windows::Win32::Storage::FileSystem::{CreateFileW, FILE_ATTRIBUTE_NORMAL, FILE_SHARE_READ, OPEN_EXISTING};

type Result<T> = std::result::Result<T, String>;

pub fn total_bytes() -> u64 {
    FILES.iter().map(|f| f.bytes).sum()
}

/// Whether every file is there with the right size. The hashes are checked later, by `lock_and_verify`.
pub fn installed(folder: &Path) -> bool {
    FILES.iter().all(|f| has_right_size(folder, f))
}

fn has_right_size(folder: &Path, file: &ModelFile) -> bool {
    std::fs::metadata(folder.join(file.name)).is_ok_and(|m| m.len() == file.bytes)
}

/// Downloads the files that are missing. A file gets its real name only after its hash matched.
pub fn download(folder: &Path, progress: &dyn Fn(u64)) -> Result<()> {
    std::fs::create_dir_all(folder).map_err(|e| e.to_string())?;
    let mut done = 0;
    for file in &FILES {
        if !has_right_size(folder, file) {
            let partial = folder.join(format!("{}.partial", file.name));
            let result = fetch(file, &partial, &|bytes| progress(done + bytes))
                .and_then(|()| std::fs::rename(&partial, folder.join(file.name)).map_err(|e| e.to_string()));
            if result.is_err() {
                let _ = std::fs::remove_file(&partial);
            }
            result?;
        }
        done += file.bytes;
        progress(done);
    }
    Ok(())
}

/// Keeps the checked files from being changed or replaced for as long as it lives.
pub struct Locks(Vec<HANDLE>);

impl Drop for Locks {
    fn drop(&mut self) {
        for handle in &self.0 {
            unsafe {
                let _ = CloseHandle(*handle);
            }
        }
    }
}

/// Locks the runtime and every model file against writing, then checks its hash, so what was checked is what gets loaded. A
/// wrong model file is deleted, so the next start downloads it again.
pub fn lock_and_verify(runtime: &Path, folder: &Path) -> Result<Locks> {
    let mut locks = Locks(Vec::new());
    let models = FILES.iter().map(|file| (file, folder.join(file.name)));
    for (file, path) in std::iter::once((&RUNTIME, runtime.to_path_buf())).chain(models) {
        let wide = HSTRING::from(path.as_os_str());
        let handle =
            unsafe { CreateFileW(&wide, GENERIC_READ.0, FILE_SHARE_READ, None, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, None) }
                .map_err(|e| format!("{}: {}", file.name, e.message()))?;
        locks.0.push(handle);
        let mut hash = Sha256::new()?;
        let mut reader = File::open(&path).map_err(|e| e.to_string())?;
        let mut buffer = vec![0; 1 << 20];
        loop {
            match reader.read(&mut buffer).map_err(|e| e.to_string())? {
                0 => break,
                n => hash.update(&buffer[..n])?,
            }
        }
        drop(reader);
        if hash.finish()? != file.sha256 {
            if file == &RUNTIME {
                return Err("onnxruntime.dll is not the one that came with SaySo. Unzip SaySo again.".into());
            }
            drop(locks);
            let _ = std::fs::remove_file(&path);
            return Err(format!("{} is damaged and was removed. Start SaySo again to download it.", file.name));
        }
    }
    Ok(locks)
}

fn fetch(file: &ModelFile, to: &Path, progress: &dyn Fn(u64)) -> Result<()> {
    let mut out = File::create(to).map_err(|e| e.to_string())?;
    let mut hash = Sha256::new()?;
    let (mut done, mut failures) = (0, 0);
    // Wi-Fi drops and laptops sleep. Each try goes on where the last one stopped, and progress resets the count.
    while let Err(problem) = receive(file, &mut done, &mut |bytes, done| {
        hash.update(bytes)?;
        out.write_all(bytes).map_err(|e| e.to_string())?;
        progress(done);
        failures = 0;
        Ok(())
    }) {
        failures += 1;
        if failures == 5 {
            return Err(format!("{problem} Start SaySo again to retry."));
        }
        std::thread::sleep(std::time::Duration::from_secs(2 * failures));
    }
    out.sync_all().map_err(|e| e.to_string())?;
    if hash.finish()? != file.sha256 {
        return Err(format!("{} failed its checksum. Nothing was installed.", file.name));
    }
    Ok(())
}

/// Downloads `file` from byte `done` on, and moves `done` along.
fn receive(file: &ModelFile, done: &mut u64, take: &mut dyn FnMut(&[u8], u64) -> Result<()>) -> Result<()> {
    let object = HSTRING::from(format!("/Avifenesh/Phonon-2-ONNX/resolve/{REVISION}/{}", file.name));
    let failed = |e: windows::core::Error| format!("Download of {} failed: {}", file.name, e.message());
    let range: Vec<u16> = format!("Range: bytes={done}-").encode_utf16().collect();
    let (headers, expected_status) = if *done == 0 { (None, 200) } else { (Some(&range[..]), 206) };
    unsafe {
        let session =
            Internet::new(WinHttpOpen(w!("SaySo"), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, PCWSTR::null(), PCWSTR::null(), 0))?;
        WinHttpSetTimeouts(session.0, 30_000, 30_000, 30_000, 30_000).map_err(failed)?;
        let connection = Internet::new(WinHttpConnect(session.0, w!("huggingface.co"), 443, 0))?;
        // Hugging Face redirects large files to its storage servers. WinHTTP refuses a redirect from HTTPS to plain HTTP, and the
        // pinned hash decides whether the content is accepted, whichever server sent it.
        let request = Internet::new(WinHttpOpenRequest(
            connection.0,
            w!("GET"),
            &object,
            PCWSTR::null(),
            PCWSTR::null(),
            std::ptr::null(),
            WINHTTP_FLAG_SECURE,
        ))?;
        WinHttpSendRequest(request.0, headers, None, 0, 0, 0).map_err(failed)?;
        WinHttpReceiveResponse(request.0, std::ptr::null_mut()).map_err(failed)?;
        let (mut status, mut size) = (0u32, 4u32);
        WinHttpQueryHeaders(
            request.0,
            WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            PCWSTR::null(),
            Some((&raw mut status).cast()),
            &mut size,
            std::ptr::null_mut(),
        )
        .map_err(failed)?;
        if status != expected_status {
            return Err(format!("Download of {} failed: the server answered {status}.", file.name));
        }
        let mut buffer = vec![0u8; 1 << 18];
        loop {
            let mut read = 0;
            WinHttpReadData(request.0, buffer.as_mut_ptr().cast(), buffer.len() as u32, &mut read).map_err(failed)?;
            if read == 0 {
                break;
            }
            *done += read as u64;
            if *done > file.bytes {
                return Err(format!("{} is larger than expected.", file.name));
            }
            take(&buffer[..read as usize], *done)?;
        }
    }
    if *done < file.bytes {
        return Err(format!("Download of {} stopped early.", file.name));
    }
    Ok(())
}

/// A WinHTTP handle, closed on drop.
struct Internet(*mut c_void);

impl Internet {
    fn new(handle: *mut c_void) -> Result<Internet> {
        if handle.is_null() {
            return Err(windows::core::Error::from_thread().message());
        }
        Ok(Internet(handle))
    }
}

impl Drop for Internet {
    fn drop(&mut self) {
        unsafe {
            let _ = WinHttpCloseHandle(self.0);
        }
    }
}

/// SHA-256 from Windows, which uses the processor's own instructions for it.
struct Sha256(BCRYPT_HASH_HANDLE);

impl Sha256 {
    fn new() -> Result<Sha256> {
        let mut handle = BCRYPT_HASH_HANDLE::default();
        let status = unsafe { BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &mut handle, None, None, 0) };
        status.ok().map_err(|e| e.message())?;
        Ok(Sha256(handle))
    }

    fn update(&mut self, data: &[u8]) -> Result<()> {
        unsafe { BCryptHashData(self.0, data, 0) }.ok().map_err(|e| e.message())
    }

    fn finish(self) -> Result<String> {
        let mut digest = [0u8; 32];
        unsafe { BCryptFinishHash(self.0, &mut digest, 0) }.ok().map_err(|e| e.message())?;
        Ok(digest.iter().map(|b| format!("{b:02x}")).collect())
    }
}

impl Drop for Sha256 {
    fn drop(&mut self) {
        unsafe {
            let _ = BCryptDestroyHash(self.0);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hashes_a_known_value() {
        let mut hash = Sha256::new().unwrap();
        hash.update(b"a").unwrap();
        hash.update(b"bc").unwrap();
        assert_eq!(hash.finish().unwrap(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    }

    /// Fetches the 94 KB vocabulary from the real server, so a change in redirects or TLS shows up here.
    #[test]
    fn downloads_a_pinned_file_and_rejects_a_wrong_hash() {
        let folder = std::env::temp_dir().join(format!("sayso-test-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let vocab = FILES.iter().find(|f| f.name == "vocab.txt").unwrap();
        let path = folder.join("vocab.txt");
        fetch(vocab, &path, &|_| {}).unwrap();
        assert_eq!(std::fs::metadata(&path).unwrap().len(), vocab.bytes);
        let wrong = ModelFile { sha256: FILES[0].sha256, ..*vocab };
        assert!(fetch(&wrong, &path, &|_| {}).unwrap_err().contains("checksum"));
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
