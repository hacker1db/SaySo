//! Watches the dictation key with Raw Input, which reports left and right keys and every release. SaySo looks only at whether an
//! event is the dictation key; other keys are neither kept nor logged.

use std::ffi::c_void;
use std::mem::size_of;

use windows::core::Result;
use windows::Win32::Foundation::{HWND, LPARAM};
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::Input::*;
use windows::Win32::UI::WindowsAndMessaging::{RI_KEY_BREAK, RI_KEY_E0};

use crate::settings::Trigger;

const SCAN_RIGHT_SHIFT: u16 = 0x36;

/// One key going down or up.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Key {
    pub trigger: bool,
    pub down: bool,
}

/// Sends keyboard events to `window` even when another app is in front.
pub fn listen(window: HWND) -> Result<()> {
    let keyboard = RAWINPUTDEVICE { usUsagePage: 1, usUsage: 6, dwFlags: RIDEV_INPUTSINK, hwndTarget: window };
    unsafe { RegisterRawInputDevices(&[keyboard], size_of::<RAWINPUTDEVICE>() as u32) }
}

/// Decodes a WM_INPUT message.
pub fn decode(message: LPARAM, trigger: Trigger) -> Option<Key> {
    let mut input = RAWINPUT::default();
    let mut size = size_of::<RAWINPUT>() as u32;
    let header = size_of::<RAWINPUTHEADER>() as u32;
    let handle = HRAWINPUT(message.0 as *mut c_void);
    // SAFETY: `input` is exactly `size` bytes, and a keyboard event is never larger than RAWINPUT.
    let read = unsafe { GetRawInputData(handle, RID_INPUT, Some((&raw mut input).cast()), &mut size, header) };
    if read == u32::MAX || read == 0 || input.header.dwType != RIM_TYPEKEYBOARD.0 {
        return None;
    }
    let key = unsafe { input.data.keyboard };
    classify(key.VKey, key.MakeCode, key.Flags as u32, trigger)
}

fn classify(vkey: u16, scan: u16, flags: u32, trigger: Trigger) -> Option<Key> {
    if vkey == 0xFF {
        return None; // filler that some keyboards send as part of another key
    }
    let is_trigger = match trigger {
        Trigger::RightCtrl => vkey == VK_CONTROL.0 && flags & RI_KEY_E0 != 0,
        Trigger::RightShift => vkey == VK_SHIFT.0 && scan == SCAN_RIGHT_SHIFT,
    };
    Some(Key { trigger: is_trigger, down: flags & RI_KEY_BREAK == 0 })
}

fn held(key: VIRTUAL_KEY) -> bool {
    unsafe { GetAsyncKeyState(key.0 as i32) < 0 }
}

/// Whether the dictation key is down right now. Windows does not report a release that happens on the lock screen or in an app
/// running as administrator, so a held key has to be checked.
pub fn trigger_held(trigger: Trigger) -> bool {
    held(match trigger {
        Trigger::RightCtrl => VK_RCONTROL,
        Trigger::RightShift => VK_RSHIFT,
    })
}

/// Whether a key that would change Ctrl+V into another shortcut is down.
pub fn modifier_held() -> bool {
    [VK_CONTROL, VK_SHIFT, VK_MENU, VK_LWIN, VK_RWIN].into_iter().any(held)
}

/// A mouse button during the hold means Ctrl+click, not dictation.
pub fn mouse_button_held() -> bool {
    [VK_LBUTTON, VK_RBUTTON, VK_MBUTTON].into_iter().any(held)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tells_left_from_right() {
        let ctrl = |flags| classify(VK_CONTROL.0, 0x1D, flags, Trigger::RightCtrl).unwrap();
        assert_eq!(ctrl(RI_KEY_E0), Key { trigger: true, down: true });
        assert_eq!(ctrl(RI_KEY_E0 | RI_KEY_BREAK), Key { trigger: true, down: false });
        assert_eq!(ctrl(0), Key { trigger: false, down: true });
        let shift = |scan| classify(VK_SHIFT.0, scan, 0, Trigger::RightShift).unwrap().trigger;
        assert!(shift(0x36));
        assert!(!shift(0x2A));
        assert_eq!(classify(0xFF, 0, 0, Trigger::RightCtrl), None);
    }
}
