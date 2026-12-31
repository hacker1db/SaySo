//! Downloads the pinned model files and checks them.

use std::ffi::c_void;
use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;

use sayso_engine::model::{ModelFile, FILES, REVISION};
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

/// Locks every file against writing, then checks its hash, so what was checked is what gets loaded. A wrong file is deleted, so
/// the next start downloads it again.
pub fn lock_and_verify(folder: &Path) -> Result<Locks> {
    let mut locks = Locks(Vec::new());
    for file in &FILES {
        let path = folder.join(file.name);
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
            drop(locks);
            let _ = std::fs::remove_file(&path);
            return Err(format!("{} is damaged and was removed. Start SaySo again to download it.", file.name));
        }
    }
    Ok(locks)
}

fn fetch(file: &ModelFile, to: &Path, progress: &dyn Fn(u64)) -> Result<()> {
    let object = HSTRING::from(format!("/Avifenesh/Phonon-2-ONNX/resolve/{REVISION}/{}", file.name));
    let failed = |e: windows::core::Error| format!("Download of {} failed: {}", file.name, e.message());
    let mut out = File::create(to).map_err(|e| e.to_string())?;
    let mut hash = Sha256::new()?;
    let mut total = 0u64;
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
        WinHttpSendRequest(request.0, None, None, 0, 0, 0).map_err(failed)?;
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
        if status != 200 {
            return Err(format!("Download of {} failed: the server answered {status}.", file.name));
        }
        let mut buffer = vec![0u8; 1 << 18];
        loop {
            let mut read = 0;
            WinHttpReadData(request.0, buffer.as_mut_ptr().cast(), buffer.len() as u32, &mut read).map_err(failed)?;
            if read == 0 {
                break;
            }
            total += read as u64;
            if total > file.bytes {
                return Err(format!("{} is larger than expected.", file.name));
            }
            hash.update(&buffer[..read as usize])?;
            out.write_all(&buffer[..read as usize]).map_err(|e| e.to_string())?;
            progress(total);
        }
    }
    out.sync_all().map_err(|e| e.to_string())?;
    if hash.finish()? != file.sha256 {
        return Err(format!("{} failed its checksum. Nothing was installed.", file.name));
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
