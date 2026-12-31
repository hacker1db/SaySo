//! The icon near the clock and its menu. The menu is the whole settings screen.

use windows::core::{w, Result, HSTRING, PCWSTR};
use windows::Win32::Foundation::{ERROR_FILE_NOT_FOUND, HWND, POINT};
use windows::Win32::System::Registry::*;
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use super::WM_TRAY;
use crate::settings::{Settings, Trigger};

const RUN_KEY: PCWSTR = w!("Software\\Microsoft\\Windows\\CurrentVersion\\Run");

pub struct State {
    pub status: String,
    pub settings: Settings,
    pub has_transcript: bool,
}

pub enum Pick {
    CopyLast,
    Change(Settings),
    EditWords,
    ToggleAutostart,
    Quit,
}

/// The message Explorer sends when it restarts, after which every icon must be added again.
pub fn taskbar_created() -> u32 {
    static MESSAGE: std::sync::OnceLock<u32> = std::sync::OnceLock::new();
    *MESSAGE.get_or_init(|| unsafe { RegisterWindowMessageW(w!("TaskbarCreated")) })
}

fn icon_data(window: HWND, tip: &str) -> NOTIFYICONDATAW {
    let mut data = NOTIFYICONDATAW {
        cbSize: size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: window,
        uID: 1,
        uFlags: NIF_MESSAGE | NIF_ICON | NIF_TIP,
        uCallbackMessage: WM_TRAY,
        hIcon: unsafe { LoadIconW(None, IDI_APPLICATION) }.unwrap_or_default(),
        ..Default::default()
    };
    // The last element stays 0, which ends the text.
    let room = data.szTip.len() - 1;
    for (to, from) in data.szTip[..room].iter_mut().zip(tip.encode_utf16()) {
        *to = from;
    }
    data
}

pub fn add(window: HWND, tip: &str) {
    unsafe {
        let _ = Shell_NotifyIconW(NIM_ADD, &icon_data(window, tip));
    }
}

pub fn set_tip(window: HWND, tip: &str) {
    unsafe {
        let _ = Shell_NotifyIconW(NIM_MODIFY, &icon_data(window, tip));
    }
}

pub fn remove(window: HWND) {
    unsafe {
        let _ = Shell_NotifyIconW(NIM_DELETE, &icon_data(window, ""));
    }
}

/// Shows the menu at the mouse and waits for a choice.
pub fn menu(window: HWND, state: &State) -> Option<Pick> {
    let settings = &state.settings;
    let with = |change: fn(&mut Settings)| {
        let mut new = settings.clone();
        change(&mut new);
        Pick::Change(new)
    };
    let key = |trigger: Trigger| format!("Key: {}", trigger.title());
    // Each line: text, whether it is ticked, and what it does. No action means the line is only information.
    let lines: Vec<Option<(String, bool, Option<Pick>)>> = vec![
        Some((state.status.clone(), false, None)),
        Some(("Copy last transcript".into(), false, state.has_transcript.then_some(Pick::CopyLast))),
        None,
        Some((key(Trigger::RightCtrl), settings.trigger == Trigger::RightCtrl, Some(with(|s| s.trigger = Trigger::RightCtrl)))),
        Some((
            key(Trigger::RightShift),
            settings.trigger == Trigger::RightShift,
            Some(with(|s| s.trigger = Trigger::RightShift)),
        )),
        None,
        Some(("Remove \"um\", repeats and false starts".into(), settings.tidy, Some(with(|s| s.tidy = !s.tidy)))),
        Some(("Custom words...".into(), false, Some(Pick::EditWords))),
        Some(("Start with Windows".into(), autostart(), Some(Pick::ToggleAutostart))),
        None,
        Some(("Quit SaySo".into(), false, Some(Pick::Quit))),
    ];
    let picked = unsafe {
        let menu = CreatePopupMenu().ok()?;
        for (i, line) in lines.iter().enumerate() {
            let _ = match line {
                None => AppendMenuW(menu, MF_SEPARATOR, 0, PCWSTR::null()),
                Some((text, ticked, action)) => {
                    let mut flags = MF_STRING;
                    if *ticked {
                        flags |= MF_CHECKED;
                    }
                    if action.is_none() {
                        flags |= MF_GRAYED;
                    }
                    AppendMenuW(menu, flags, i + 1, &HSTRING::from(text.as_str()))
                }
            };
        }
        let mut mouse = POINT::default();
        let _ = GetCursorPos(&mut mouse);
        // Without this the menu stays open when the user clicks elsewhere.
        let _ = SetForegroundWindow(window);
        let picked = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, mouse.x, mouse.y, None, window, None);
        let _ = DestroyMenu(menu);
        picked.0 as usize
    };
    lines.into_iter().nth(picked.checked_sub(1)?)??.2
}

fn startup_command() -> Result<String> {
    Ok(format!("\"{}\"", std::env::current_exe().map_err(windows::core::Error::from)?.display()))
}

/// Whether Windows starts this copy of SaySo. An entry for a copy that was moved or deleted does not count.
pub fn autostart() -> bool {
    let mut value = [0u16; 1024];
    let mut size = size_of_val(&value) as u32;
    let data = Some(value.as_mut_ptr().cast());
    let read = unsafe { RegGetValueW(HKEY_CURRENT_USER, RUN_KEY, w!("SaySo"), RRF_RT_REG_SZ, None, data, Some(&mut size)) };
    let text = String::from_utf16_lossy(&value[..(size as usize / 2).saturating_sub(1).min(value.len())]);
    read.is_ok() && startup_command().is_ok_and(|command| command.eq_ignore_ascii_case(&text))
}

/// Adds or removes SaySo in the current user's startup list. This needs no administrator rights.
pub fn set_autostart(on: bool) -> Result<()> {
    unsafe {
        if !on {
            return match RegDeleteKeyValueW(HKEY_CURRENT_USER, RUN_KEY, w!("SaySo")) {
                ERROR_FILE_NOT_FOUND => Ok(()),
                result => result.ok(),
            };
        }
        let command: Vec<u16> = startup_command()?.encode_utf16().chain([0]).collect();
        let bytes = (command.len() * 2) as u32;
        RegSetKeyValueW(HKEY_CURRENT_USER, RUN_KEY, w!("SaySo"), REG_SZ.0, Some(command.as_ptr().cast()), bytes).ok()
    }
}
