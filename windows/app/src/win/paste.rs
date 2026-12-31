//! Puts text on the clipboard and pastes it into the app in front.

use std::mem::size_of;

use windows::core::{w, Error, Result, PCWSTR};
use windows::Win32::Foundation::{CloseHandle, GlobalFree, HANDLE, HWND};
use windows::Win32::Security::{GetTokenInformation, TokenElevation, TOKEN_ELEVATION, TOKEN_QUERY};
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};
use windows::Win32::System::Ole::CF_UNICODETEXT;
use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcess, OpenProcessToken, PROCESS_QUERY_LIMITED_INFORMATION};
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::GetWindowThreadProcessId;

/// Copies `text`, marked so that clipboard history and cloud sync leave it out: a dictation can be private.
pub fn copy(window: HWND, text: &str) -> Result<()> {
    let _open = Clipboard::open(window)?;
    let zero = 0u32.to_le_bytes();
    unsafe {
        EmptyClipboard()?;
        for (name, data) in [
            (w!("ExcludeClipboardContentFromMonitorProcessing"), &zero[..]),
            (w!("CanIncludeInClipboardHistory"), &zero[..]),
            (w!("CanUploadToCloudClipboard"), &zero[..]),
        ] {
            put(RegisterClipboardFormatW::<PCWSTR>(name), data)?;
        }
    }
    let wide: Vec<u8> = text.replace('\0', "").encode_utf16().chain([0]).flat_map(u16::to_le_bytes).collect();
    put(CF_UNICODETEXT.0 as u32, &wide)
}

struct Clipboard;

impl Clipboard {
    /// Another app can hold the clipboard for a moment, so this tries for up to 100 ms.
    fn open(window: HWND) -> Result<Clipboard> {
        let mut tries = 0;
        loop {
            match unsafe { OpenClipboard(Some(window)) } {
                Ok(()) => return Ok(Clipboard),
                Err(e) if tries == 20 => return Err(e),
                Err(_) => std::thread::sleep(std::time::Duration::from_millis(5)),
            }
            tries += 1;
        }
    }
}

impl Drop for Clipboard {
    fn drop(&mut self) {
        unsafe {
            let _ = CloseClipboard();
        }
    }
}

fn put(format: u32, data: &[u8]) -> Result<()> {
    unsafe {
        let memory = GlobalAlloc(GMEM_MOVEABLE, data.len())?;
        let target = GlobalLock(memory);
        if target.is_null() {
            let error = Error::from_thread();
            let _ = GlobalFree(Some(memory));
            return Err(error);
        }
        std::ptr::copy_nonoverlapping(data.as_ptr(), target.cast(), data.len());
        let _ = GlobalUnlock(memory);
        // From here the clipboard owns the memory, unless it refused it.
        if let Err(e) = SetClipboardData(format, Some(HANDLE(memory.0))) {
            let _ = GlobalFree(Some(memory));
            return Err(e);
        }
    }
    Ok(())
}

/// Presses Ctrl+V. Returns false if Windows did not accept the keys.
pub fn press_ctrl_v() -> bool {
    let key = |vk: VIRTUAL_KEY, flags| INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: vk, wScan: 0, dwFlags: flags, time: 0, dwExtraInfo: 0 } },
    };
    let up = KEYEVENTF_KEYUP;
    let down = KEYBD_EVENT_FLAGS(0);
    let keys = [key(VK_CONTROL, down), key(VK_V, down), key(VK_V, up), key(VK_CONTROL, up)];
    unsafe { SendInput(&keys, size_of::<INPUT>() as i32) as usize == keys.len() }
}

/// Whether Windows will drop our key presses because `window` belongs to an app running as administrator and SaySo is not.
/// Windows reports no error in that case, so this has to be asked first.
pub fn blocked_by_elevation(window: HWND) -> bool {
    unsafe {
        let mut process = 0;
        GetWindowThreadProcessId(window, Some(&mut process));
        let Ok(handle) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, process) else { return false };
        // Reading the token of an elevated process is refused, so a refusal counts as elevated.
        let target = elevated(handle).unwrap_or(true);
        let _ = CloseHandle(handle);
        target && !elevated(GetCurrentProcess()).unwrap_or(false)
    }
}

unsafe fn elevated(process: HANDLE) -> Result<bool> {
    let mut token = HANDLE::default();
    OpenProcessToken(process, TOKEN_QUERY, &mut token)?;
    let mut info = TOKEN_ELEVATION::default();
    let size = size_of::<TOKEN_ELEVATION>() as u32;
    let read = GetTokenInformation(token, TokenElevation, Some((&raw mut info).cast()), size, &mut 0);
    let _ = CloseHandle(token);
    read.map(|()| info.TokenIsElevated != 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn copies_unicode_text() {
        copy(HWND::default(), "Caf\u{e9} \u{1f600}\0!").unwrap();
        let _open = Clipboard::open(HWND::default()).unwrap();
        let text = unsafe {
            let memory = windows::Win32::Foundation::HGLOBAL(GetClipboardData(CF_UNICODETEXT.0 as u32).unwrap().0);
            let text = PCWSTR(GlobalLock(memory).cast()).to_string().unwrap();
            let _ = GlobalUnlock(memory);
            text
        };
        assert_eq!(text, "Caf\u{e9} \u{1f600}!");
    }
}
