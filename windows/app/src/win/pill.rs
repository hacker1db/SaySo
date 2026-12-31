//! The small window at the bottom of the screen that shows SaySo is listening. It never takes the keyboard focus.

use windows::core::{w, Result};
use windows::Win32::Foundation::{COLORREF, HINSTANCE, HWND, LPARAM, LRESULT, RECT, WPARAM};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::UI::HiDpi::GetDpiForSystem;
use windows::Win32::UI::WindowsAndMessaging::*;

use super::WM_PILL_CLICKED;

const WIDTH: i32 = 380;
const HEIGHT: i32 = 40;

pub struct Pill {
    window: HWND,
}

impl Pill {
    /// Clicks are sent to `owner` as WM_PILL_CLICKED.
    pub fn new(instance: HINSTANCE, owner: HWND) -> Result<Pill> {
        unsafe {
            let class = WNDCLASSEXW {
                cbSize: size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(window_proc),
                hInstance: instance,
                hCursor: LoadCursorW(None, IDC_HAND)?,
                lpszClassName: w!("SaySoPill"),
                ..Default::default()
            };
            RegisterClassExW(&class);
            let style = WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW;
            // The owner is also kept as the window's user data, for the click message.
            let window = CreateWindowExW(
                style,
                w!("SaySoPill"),
                w!("SaySo"),
                WS_POPUP,
                0,
                0,
                0,
                0,
                Some(owner),
                None,
                Some(instance),
                None,
            )?;
            SetWindowLongPtrW(window, GWLP_USERDATA, owner.0 as isize);
            Ok(Pill { window })
        }
    }

    pub fn show(&self, text: &str) {
        unsafe {
            let dpi = GetDpiForSystem() as i32;
            let (width, height) = (WIDTH * dpi / 96, HEIGHT * dpi / 96);
            let mut area = RECT::default();
            let _ =
                SystemParametersInfoW(SPI_GETWORKAREA, 0, Some((&raw mut area).cast()), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0));
            let x = (area.left + area.right - width) / 2;
            let y = area.bottom - height - 24 * dpi / 96;
            let _ = SetWindowTextW(self.window, &windows::core::HSTRING::from(text));
            let _ = SetWindowPos(self.window, Some(HWND_TOPMOST), x, y, width, height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
            let _ = InvalidateRect(Some(self.window), None, false);
        }
    }

    pub fn hide(&self) {
        unsafe {
            let _ = ShowWindow(self.window, SW_HIDE);
        }
    }
}

unsafe extern "system" fn window_proc(window: HWND, message: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    match message {
        WM_PAINT => {
            paint(window);
            LRESULT(0)
        }
        WM_LBUTTONUP => {
            let owner = HWND(GetWindowLongPtrW(window, GWLP_USERDATA) as *mut _);
            let _ = PostMessageW(Some(owner), WM_PILL_CLICKED, WPARAM(0), LPARAM(0));
            LRESULT(0)
        }
        WM_MOUSEACTIVATE => LRESULT(MA_NOACTIVATE as isize),
        _ => DefWindowProcW(window, message, wparam, lparam),
    }
}

unsafe fn paint(window: HWND) {
    let mut state = PAINTSTRUCT::default();
    let dc = BeginPaint(window, &mut state);
    let mut area = RECT::default();
    let _ = GetClientRect(window, &mut area);
    let background = CreateSolidBrush(COLORREF(0x0020_2020));
    FillRect(dc, &area, background);
    let _ = DeleteObject(background.into());
    let height = -14 * GetDpiForSystem() as i32 / 96;
    let font = CreateFontW(
        height,
        0,
        0,
        0,
        FW_NORMAL.0 as i32,
        0,
        0,
        0,
        DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS,
        CLIP_DEFAULT_PRECIS,
        CLEARTYPE_QUALITY,
        0,
        w!("Segoe UI"),
    );
    let previous = SelectObject(dc, font.into());
    SetTextColor(dc, COLORREF(0x00FF_FFFF));
    SetBkMode(dc, TRANSPARENT);
    let mut text = [0u16; 256];
    let length = GetWindowTextW(window, &mut text) as usize;
    DrawTextW(dc, &mut text[..length], &mut area, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX);
    SelectObject(dc, previous);
    let _ = DeleteObject(font.into());
    let _ = EndPaint(window, &state);
}
