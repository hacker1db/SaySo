//! SaySo for Windows: hold or double-tap a key, talk, and the text is pasted into the app you are using.
#![cfg_attr(windows, windows_subsystem = "windows")]
// On other systems only the platform-independent parts build, for their tests.
#![cfg_attr(not(windows), allow(dead_code))]

mod settings;
mod stream;
#[cfg(windows)]
mod win;

fn main() {
    #[cfg(windows)]
    win::run();
    #[cfg(not(windows))]
    eprintln!("SaySo for Windows runs only on Windows.");
}
