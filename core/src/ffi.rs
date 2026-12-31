//! C ABI boundary for `sayso_core`.
//!
//! Ownership contract:
//! - Input byte/float slices are borrowed for the duration of the call only.
//!   A null pointer with `len == 0` is accepted as an empty slice; a null pointer
//!   with `len > 0` returns `SAYSO_ERR_NULL`.
//! - Returned `SaysoBuf`, `SaysoF32Buf`, and `SaysoStrList` values are owned by
//!   the caller and MUST be released via `sayso_buf_free`, `sayso_f32_buf_free`,
//!   and `sayso_str_list_free` respectively.
//! - No Rust panic may unwind across `extern "C"`; every entry point catches
//!   unwinds and returns `SAYSO_ERR_PANIC` (-1).

use std::panic::{catch_unwind, AssertUnwindSafe};

pub const SAYSO_OK: i32 = 0;
pub const SAYSO_ERR_NULL: i32 = 1;
pub const SAYSO_ERR_INVALID_UTF8: i32 = 2;
pub const SAYSO_ERR_INVALID_ARG: i32 = 3;
pub const SAYSO_ERR_IO: i32 = 4;
pub const SAYSO_ERR_PANIC: i32 = -1;

/// Owned UTF-8 / byte buffer allocated by Rust. Free with `sayso_buf_free`.
#[repr(C)]
pub struct SaysoBuf {
    pub ptr: *mut u8,
    pub len: usize,
    pub cap: usize,
}

impl SaysoBuf {
    pub fn empty() -> Self {
        Self {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        }
    }

    pub fn from_vec(mut v: Vec<u8>) -> Self {
        if v.is_empty() {
            return Self::empty();
        }
        v.shrink_to_fit();
        let ptr = v.as_mut_ptr();
        let len = v.len();
        let cap = v.capacity();
        std::mem::forget(v);
        Self { ptr, len, cap }
    }

    pub fn from_string(s: String) -> Self {
        Self::from_vec(s.into_bytes())
    }
}

/// Owned `f32` buffer allocated by Rust. Free with `sayso_f32_buf_free`.
#[repr(C)]
pub struct SaysoF32Buf {
    pub ptr: *mut f32,
    pub len: usize,
    pub cap: usize,
}

impl SaysoF32Buf {
    pub fn empty() -> Self {
        Self {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        }
    }

    pub fn from_vec(mut v: Vec<f32>) -> Self {
        if v.is_empty() {
            return Self::empty();
        }
        v.shrink_to_fit();
        let ptr = v.as_mut_ptr();
        let len = v.len();
        let cap = v.capacity();
        std::mem::forget(v);
        Self { ptr, len, cap }
    }
}

/// Owned list of UTF-8 buffers allocated by Rust. Free with `sayso_str_list_free`.
#[repr(C)]
pub struct SaysoStrList {
    pub items: *mut SaysoBuf,
    pub len: usize,
    pub cap: usize,
}

impl SaysoStrList {
    pub fn empty() -> Self {
        Self {
            items: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        }
    }

    pub fn from_vec(v: Vec<String>) -> Self {
        if v.is_empty() {
            return Self::empty();
        }
        let mut bufs: Vec<SaysoBuf> = v.into_iter().map(SaysoBuf::from_string).collect();
        bufs.shrink_to_fit();
        let items = bufs.as_mut_ptr();
        let len = bufs.len();
        let cap = bufs.capacity();
        std::mem::forget(bufs);
        Self { items, len, cap }
    }
}

/// Borrowed UTF-8 slice passed from C/Swift into Rust.
#[repr(C)]
#[derive(Copy, Clone)]
pub struct SaysoStrView {
    pub ptr: *const u8,
    pub len: usize,
}

pub(crate) fn guard<F: FnOnce() -> i32>(f: F) -> i32 {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(code) => code,
        Err(_) => SAYSO_ERR_PANIC,
    }
}

/// Safety: caller must pass either `(null, 0)` or a valid readable range of `len` bytes.
pub(crate) unsafe fn read_bytes<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], i32> {
    if len == 0 {
        return Ok(&[]);
    }
    if ptr.is_null() {
        return Err(SAYSO_ERR_NULL);
    }
    // SAFETY: Caller guarantees `ptr` is valid for `len` bytes for the duration of the FFI call.
    Ok(unsafe { std::slice::from_raw_parts(ptr, len) })
}

/// Safety: caller must pass either `(null, 0)` or valid UTF-8 of `len` bytes.
pub(crate) unsafe fn read_str<'a>(ptr: *const u8, len: usize) -> Result<&'a str, i32> {
    // SAFETY: Delegates pointer/length validation to `read_bytes`.
    let bytes = unsafe { read_bytes(ptr, len)? };
    std::str::from_utf8(bytes).map_err(|_| SAYSO_ERR_INVALID_UTF8)
}

#[no_mangle]
pub extern "C" fn sayso_abi_version() -> u32 {
    crate::ABI_VERSION
}

#[no_mangle]
pub extern "C" fn sayso_buf_free(buf: SaysoBuf) {
    let _ = guard(|| {
        if !buf.ptr.is_null() && buf.cap > 0 {
            // SAFETY: `buf` was allocated by `SaysoBuf::from_vec` with matching `(ptr, len, cap)`.
            unsafe {
                drop(Vec::from_raw_parts(buf.ptr, buf.len, buf.cap));
            }
        }
        SAYSO_OK
    });
}

#[no_mangle]
pub extern "C" fn sayso_f32_buf_free(buf: SaysoF32Buf) {
    let _ = guard(|| {
        if !buf.ptr.is_null() && buf.cap > 0 {
            // SAFETY: `buf` was allocated by `SaysoF32Buf::from_vec` with matching `(ptr, len, cap)`.
            unsafe {
                drop(Vec::from_raw_parts(buf.ptr, buf.len, buf.cap));
            }
        }
        SAYSO_OK
    });
}

#[no_mangle]
pub extern "C" fn sayso_str_list_free(list: SaysoStrList) {
    let _ = guard(|| {
        if !list.items.is_null() && list.cap > 0 {
            // SAFETY: `list` was allocated by `SaysoStrList::from_vec` with matching `(items, len, cap)`.
            let bufs = unsafe { Vec::from_raw_parts(list.items, list.len, list.cap) };
            for buf in bufs {
                if !buf.ptr.is_null() && buf.cap > 0 {
                    // SAFETY: Each element was allocated by `SaysoBuf::from_vec`.
                    unsafe {
                        drop(Vec::from_raw_parts(buf.ptr, buf.len, buf.cap));
                    }
                }
            }
        }
        SAYSO_OK
    });
}

/// Safety: `out` must be non-null and writable for a single `SaysoBuf`.
unsafe fn write_buf(out: *mut SaysoBuf, s: String) -> i32 {
    if out.is_null() {
        return SAYSO_ERR_NULL;
    }
    // SAFETY: Caller verified `out` is non-null and valid for writing `SaysoBuf`.
    unsafe {
        *out = SaysoBuf::from_string(s);
    }
    SAYSO_OK
}

/// # Safety
/// `ptr`/`len` must describe valid readable UTF-8 bytes (or null with len 0); `out` must be valid for writing a `SaysoBuf`.
#[no_mangle]
pub unsafe extern "C" fn sayso_text_tidy(
    ptr: *const u8,
    len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        // SAFETY: Caller passes borrowed UTF-8 bytes valid for this call.
        let text = match unsafe { read_str(ptr, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let res = crate::text_cleanup::tidy(text);
        // SAFETY: `write_buf` checks `out` for null before writing.
        unsafe { write_buf(out, res) }
    })
}

/// # Safety
/// `ptr`/`len` must describe valid readable UTF-8 bytes (or null with len 0); `out` must be valid for writing a `SaysoBuf`.
#[no_mangle]
pub unsafe extern "C" fn sayso_text_corrections(
    ptr: *const u8,
    len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        // SAFETY: Caller passes borrowed UTF-8 bytes valid for this call.
        let text = match unsafe { read_str(ptr, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let res = crate::text_cleanup::corrections(text);
        // SAFETY: `write_buf` checks `out` for null before writing.
        unsafe { write_buf(out, res) }
    })
}

/// # Safety
/// `ptr`/`len` must describe valid readable UTF-8 bytes (or null with len 0); `out` must be valid for writing a `SaysoBuf`.
#[no_mangle]
pub unsafe extern "C" fn sayso_text_capitalize_sentences(
    ptr: *const u8,
    len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        // SAFETY: Caller passes borrowed UTF-8 bytes valid for this call.
        let text = match unsafe { read_str(ptr, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let res = crate::text_cleanup::capitalize_sentences(text);
        // SAFETY: `write_buf` checks `out` for null before writing.
        unsafe { write_buf(out, res) }
    })
}

/// # Safety
/// `text_ptr`/`text_len` and `rules_ptr`/`rules_len` must be valid readable UTF-8 slices (or null with len 0); `out` must be valid for writing a `SaysoBuf`.
#[no_mangle]
pub unsafe extern "C" fn sayso_text_apply_custom_words(
    text_ptr: *const u8,
    text_len: usize,
    rules_ptr: *const u8,
    rules_len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        // SAFETY: Caller passes borrowed UTF-8 bytes valid for this call.
        let text = match unsafe { read_str(text_ptr, text_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: Caller passes borrowed UTF-8 bytes valid for this call.
        let rules = match unsafe { read_str(rules_ptr, rules_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let res = crate::text_cleanup::apply_custom_words(text, rules);
        // SAFETY: `write_buf` checks `out` for null before writing.
        unsafe { write_buf(out, res) }
    })
}

/// # Safety
/// `rules_ptr`/`rules_len` must be valid readable UTF-8 (or null with len 0); `out` must be valid for writing a `SaysoStrList`.
#[no_mangle]
pub unsafe extern "C" fn sayso_text_custom_rules(
    rules_ptr: *const u8,
    rules_len: usize,
    out: *mut SaysoStrList,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller passes borrowed UTF-8 bytes valid for this call.
        let rules = match unsafe { read_str(rules_ptr, rules_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let pairs = crate::text_cleanup::custom_rules(rules);
        let mut flat = Vec::with_capacity(pairs.len() * 2);
        for (from, to) in pairs {
            flat.push(from);
            flat.push(to);
        }
        // SAFETY: `out` is non-null and valid for writing `SaysoStrList`.
        unsafe {
            *out = SaysoStrList::from_vec(flat);
        }
        SAYSO_OK
    })
}

/// # Safety
/// `rules_ptr`/`rules_len` must be valid readable UTF-8 (or null with len 0); `out` must be valid for writing a `bool`.
#[no_mangle]
pub unsafe extern "C" fn sayso_text_custom_words_idempotent(
    rules_ptr: *const u8,
    rules_len: usize,
    out: *mut bool,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller passes borrowed UTF-8 bytes valid for this call.
        let rules = match unsafe { read_str(rules_ptr, rules_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let res = crate::text_cleanup::custom_words_idempotent(rules);
        // SAFETY: `out` is non-null and valid for writing `bool`.
        unsafe {
            *out = res;
        }
        SAYSO_OK
    })
}

/// # Safety
/// `parts_ptr`/`parts_len` must describe a valid slice of `SaysoStrView`, each pointing to valid UTF-8; `out` must be valid for writing a `SaysoBuf`.
#[no_mangle]
pub unsafe extern "C" fn sayso_text_join(
    parts_ptr: *const SaysoStrView,
    parts_len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if parts_len > 0 && parts_ptr.is_null() {
            return SAYSO_ERR_NULL;
        }
        let views = if parts_len == 0 {
            &[]
        } else {
            // SAFETY: Caller guarantees `parts_ptr` is valid for `parts_len` `SaysoStrView` items.
            unsafe { std::slice::from_raw_parts(parts_ptr, parts_len) }
        };
        let mut parts = Vec::with_capacity(views.len());
        for v in views {
            // SAFETY: Each `SaysoStrView` points to valid UTF-8 for the duration of this call.
            match unsafe { read_str(v.ptr, v.len) } {
                Ok(s) => parts.push(s),
                Err(e) => return e,
            }
        }
        let res = crate::text_cleanup::join(&parts);
        // SAFETY: `write_buf` checks `out` for null before writing.
        unsafe { write_buf(out, res) }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn abi_version_and_buffer_roundtrip() {
        assert_eq!(sayso_abi_version(), 1);
        let b = SaysoBuf::from_string("hello".to_string());
        assert_eq!(b.len, 5);
        sayso_buf_free(b);
        sayso_buf_free(SaysoBuf::empty());

        let f = SaysoF32Buf::from_vec(vec![1.0, 2.0]);
        assert_eq!(f.len, 2);
        sayso_f32_buf_free(f);
        sayso_f32_buf_free(SaysoF32Buf::empty());

        let l = SaysoStrList::from_vec(vec!["a".into(), "bc".into()]);
        assert_eq!(l.len, 2);
        sayso_str_list_free(l);
        sayso_str_list_free(SaysoStrList::empty());

        unsafe {
            assert_eq!(read_bytes(std::ptr::null(), 0), Ok(&[][..]));
            assert_eq!(read_bytes(std::ptr::null(), 1), Err(SAYSO_ERR_NULL));
            assert_eq!(read_str(b"hi".as_ptr(), 2), Ok("hi"));
            assert_eq!(read_str([0xff_u8].as_ptr(), 1), Err(SAYSO_ERR_INVALID_UTF8));
        }
    }
}
