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

/// Safety: caller must pass either `(null, 0)` or a valid readable range of `len` `f32` values.
unsafe fn read_f32s<'a>(ptr: *const f32, len: usize) -> Result<&'a [f32], i32> {
    if len == 0 {
        return Ok(&[]);
    }
    if ptr.is_null() {
        return Err(SAYSO_ERR_NULL);
    }
    // SAFETY: Caller guarantees `ptr` is aligned and valid for `len` floats for this call.
    Ok(unsafe { std::slice::from_raw_parts(ptr, len) })
}

/// Safety: caller must pass either `(null, 0)` or a valid writable range of `len` `f32` values.
unsafe fn read_f32s_mut<'a>(ptr: *mut f32, len: usize) -> Result<&'a mut [f32], i32> {
    if len == 0 {
        return Ok(&mut []);
    }
    if ptr.is_null() {
        return Err(SAYSO_ERR_NULL);
    }
    // SAFETY: Caller guarantees `ptr` is aligned and exclusively writable for `len` floats for this call.
    Ok(unsafe { std::slice::from_raw_parts_mut(ptr, len) })
}

/// C-compatible options mirror of `audio_prep::Options`.
#[repr(C)]
#[derive(Copy, Clone)]
pub struct SaysoAudioOptions {
    pub enabled: bool,
    pub trim_silence: bool,
    pub normalize: bool,
}

/// # Safety
/// `state` must be valid for reading/writing `HighPass`; `samples`/`len` must be writable floats (or null with len 0).
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_high_pass_process(
    state: *mut crate::audio_prep::HighPass,
    samples: *mut f32,
    len: usize,
) -> i32 {
    guard(|| {
        if state.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `samples` is exclusively writable for `len` floats.
        let slice = match unsafe { read_f32s_mut(samples, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `state` was checked non-null and is exclusively borrowed for this call.
        unsafe { (*state).process(slice) };
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`len` must be readable floats; `out`/`out_cap` must be writable for at least `len / 480` floats; `out_len` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_frame_energies(
    samples: *const f32,
    len: usize,
    out: *mut f32,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_len.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `samples` is readable for `len` floats.
        let src = match unsafe { read_f32s(samples, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: Caller guarantees `out` is writable for `out_cap` floats.
        let dst = match unsafe { read_f32s_mut(out, out_cap) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let written = crate::audio_prep::frame_energies_into(src, dst);
        // SAFETY: `out_len` was checked non-null.
        unsafe { *out_len = written };
        SAYSO_OK
    })
}

/// # Safety
/// `energies`/`len` must be readable floats; `out_has` and `out_threshold` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_speech_threshold(
    energies: *const f32,
    len: usize,
    out_has: *mut bool,
    out_threshold: *mut f32,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_threshold.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `energies` is readable for `len` floats.
        let e = match unsafe { read_f32s(energies, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        match crate::audio_prep::speech_threshold(e) {
            Some(t) => {
                // SAFETY: `out_has` and `out_threshold` were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_threshold = t;
                }
            }
            None => {
                // SAFETY: `out_has` and `out_threshold` were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_threshold = 0.0;
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `energies`/`len` must be readable floats; `out_mask` must be writable for `len` bytes (or null if `len == 0`).
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_speech_mask(
    energies: *const f32,
    len: usize,
    hangover: usize,
    out_mask: *mut u8,
) -> i32 {
    guard(|| {
        // SAFETY: Caller guarantees `energies` is readable for `len` floats.
        let e = match unsafe { read_f32s(energies, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        if len > 0 && out_mask.is_null() {
            return SAYSO_ERR_NULL;
        }
        let mask = crate::audio_prep::speech_mask_bytes(e, hangover);
        if len > 0 {
            // SAFETY: Caller guarantees `out_mask` is writable for `len` bytes.
            let dst = unsafe { std::slice::from_raw_parts_mut(out_mask, len) };
            dst.copy_from_slice(&mask);
        }
        SAYSO_OK
    })
}

/// # Safety
/// `energies`/`len` must be readable floats; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_has_speech(
    energies: *const f32,
    len: usize,
    out: *mut bool,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `energies` is readable for `len` floats.
        let e = match unsafe { read_f32s(energies, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::audio_prep::has_speech(e) };
        SAYSO_OK
    })
}

/// # Safety
/// `energies`/`len` must be readable floats; `out_has`, `out_lower`, `out_upper` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_trim_range(
    energies: *const f32,
    len: usize,
    sample_count: usize,
    out_has: *mut bool,
    out_lower: *mut usize,
    out_upper: *mut usize,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_lower.is_null() || out_upper.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `energies` is readable for `len` floats.
        let e = match unsafe { read_f32s(energies, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        match crate::audio_prep::trim_range(e, sample_count) {
            Some((lo, hi)) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_lower = lo;
                    *out_upper = hi;
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_lower = 0;
                    *out_upper = 0;
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`samples_len`, `mask`/`mask_len` must be readable; `out`/`out_cap` must be writable (`out_cap >= samples_len`); `out_len` writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_compact(
    samples: *const f32,
    samples_len: usize,
    mask: *const u8,
    mask_len: usize,
    out: *mut f32,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_len.is_null() {
            return SAYSO_ERR_NULL;
        }
        if out_cap < samples_len {
            return SAYSO_ERR_INVALID_ARG;
        }
        // SAFETY: Caller guarantees `samples`, `mask`, and `out` match their lengths.
        let src = match unsafe { read_f32s(samples, samples_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: Caller guarantees `mask` is readable for `mask_len` bytes.
        let m = match unsafe { read_bytes(mask, mask_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        // SAFETY: Caller guarantees `out` is writable for `out_cap` floats.
        let dst = match unsafe { read_f32s_mut(out, out_cap) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let written = crate::audio_prep::compact_into(src, m, dst);
        // SAFETY: `out_len` was checked non-null.
        unsafe { *out_len = written };
        SAYSO_OK
    })
}

/// # Safety
/// `energies`/`len` must be readable floats; `out_has` and `out_cut` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_plan_cut(
    energies: *const f32,
    len: usize,
    min_seconds: f64,
    max_seconds: f64,
    out_has: *mut bool,
    out_cut: *mut usize,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_cut.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `energies` is readable for `len` floats.
        let e = match unsafe { read_f32s(energies, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        match crate::audio_prep::plan_cut(e, min_seconds, max_seconds) {
            Some(cut) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_cut = cut;
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_cut = 0;
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `energies`/`len` must be readable floats; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_ends_in_pause(
    energies: *const f32,
    len: usize,
    frames: usize,
    out: *mut bool,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `energies` is readable for `len` floats.
        let e = match unsafe { read_f32s(energies, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::audio_prep::ends_in_pause(e, frames) };
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`samples_len` and `energies`/`energies_len` must be readable floats; `out_gain` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_normalization_gain(
    samples: *const f32,
    samples_len: usize,
    energies: *const f32,
    energies_len: usize,
    out_gain: *mut f32,
) -> i32 {
    guard(|| {
        if out_gain.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `samples` is readable for `samples_len` floats.
        let src = match unsafe { read_f32s(samples, samples_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: Caller guarantees `energies` is readable for `energies_len` floats.
        let e = match unsafe { read_f32s(energies, energies_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out_gain` was checked non-null.
        unsafe { *out_gain = crate::audio_prep::normalization_gain(src, e) };
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`len` must be exclusively writable floats (or null with len 0).
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_normalize_in_place(samples: *mut f32, len: usize) -> i32 {
    guard(|| {
        // SAFETY: Caller guarantees `samples` is exclusively writable for `len` floats.
        let buf = match unsafe { read_f32s_mut(samples, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let energies = crate::audio_prep::frame_energies(buf);
        let gain = crate::audio_prep::normalization_gain(buf, &energies);
        crate::audio_prep::apply_gain_in_place(buf, gain);
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`samples_len` must be readable; if `has_energies` is true, `energies`/`energies_len` must be readable;
/// `out`/`out_cap` must be writable (`out_cap >= samples_len`); `out_has_speech` and `out_len` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_prepare(
    samples: *const f32,
    samples_len: usize,
    has_energies: bool,
    energies: *const f32,
    energies_len: usize,
    options: SaysoAudioOptions,
    out: *mut f32,
    out_cap: usize,
    out_has_speech: *mut bool,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if out_has_speech.is_null() || out_len.is_null() {
            return SAYSO_ERR_NULL;
        }
        if out_cap < samples_len {
            return SAYSO_ERR_INVALID_ARG;
        }
        // SAFETY: Caller guarantees `samples` is readable for `samples_len` floats.
        let src = match unsafe { read_f32s(samples, samples_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let known = if has_energies {
            // SAFETY: Caller guarantees `energies` is readable for `energies_len` floats when `has_energies` is true.
            match unsafe { read_f32s(energies, energies_len) } {
                Ok(e) => Some(e),
                Err(e) => return e,
            }
        } else {
            None
        };
        // SAFETY: Caller guarantees `out` is writable for `out_cap` floats.
        let dst = match unsafe { read_f32s_mut(out, out_cap) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let opts = crate::audio_prep::Options {
            enabled: options.enabled,
            trim_silence: options.trim_silence,
            normalize: options.normalize,
        };
        match crate::audio_prep::prepare_into(src, known, opts, dst) {
            Some(w) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has_speech = true;
                    *out_len = w;
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has_speech = false;
                    *out_len = 0;
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `text_ptr`/`text_len` must be valid UTF-8 (or null with len 0); `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_pieces(
    text_ptr: *const u8,
    text_len: usize,
    min_words: usize,
    max_words: usize,
    out: *mut SaysoStrList,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `text_ptr`/`text_len` is valid UTF-8.
        let text = match unsafe { read_str(text_ptr, text_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let list = crate::clarify_guard::pieces(text, min_words, max_words);
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoStrList::from_vec(list) };
        SAYSO_OK
    })
}

/// # Safety
/// `text_ptr`/`text_len` must be valid UTF-8 (or null with len 0); `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_split_sentences(
    text_ptr: *const u8,
    text_len: usize,
    out: *mut SaysoStrList,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `text_ptr`/`text_len` is valid UTF-8.
        let text = match unsafe { read_str(text_ptr, text_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let list = crate::clarify_guard::split_sentences(text);
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoStrList::from_vec(list) };
        SAYSO_OK
    })
}

/// # Safety
/// `text_ptr`/`text_len` must be valid UTF-8 (or null with len 0); `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_words(
    text_ptr: *const u8,
    text_len: usize,
    out: *mut SaysoStrList,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `text_ptr`/`text_len` is valid UTF-8.
        let text = match unsafe { read_str(text_ptr, text_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let list = crate::clarify_guard::words(text);
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoStrList::from_vec(list) };
        SAYSO_OK
    })
}

/// # Safety
/// `text_ptr`/`text_len` must be valid UTF-8 (or null with len 0); `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_tokens(
    text_ptr: *const u8,
    text_len: usize,
    out: *mut SaysoStrList,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `text_ptr`/`text_len` is valid UTF-8.
        let text = match unsafe { read_str(text_ptr, text_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let list = crate::clarify_guard::tokens(text);
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoStrList::from_vec(list) };
        SAYSO_OK
    })
}

/// # Safety
/// `a_ptr`/`a_len` and `b_ptr`/`b_len` must be valid UTF-8; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_similarity(
    a_ptr: *const u8,
    a_len: usize,
    b_ptr: *const u8,
    b_len: usize,
    out: *mut f64,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `a_ptr`/`a_len` is valid UTF-8.
        let a = match unsafe { read_str(a_ptr, a_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: Caller guarantees `b_ptr`/`b_len` is valid UTF-8.
        let b = match unsafe { read_str(b_ptr, b_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::clarify_guard::similarity(a, b) };
        SAYSO_OK
    })
}

/// # Safety
/// `input_ptr`/`input_len` and `output_ptr`/`output_len` must be valid `SaysoStrView` slices;
/// `out_flags` must be writable for `input_len` bytes (or null if `input_len == 0`).
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_kept(
    input_ptr: *const SaysoStrView,
    input_len: usize,
    output_ptr: *const SaysoStrView,
    output_len: usize,
    out_flags: *mut u8,
) -> i32 {
    guard(|| {
        if (input_len > 0 && (input_ptr.is_null() || out_flags.is_null()))
            || (output_len > 0 && output_ptr.is_null())
        {
            return SAYSO_ERR_NULL;
        }
        let in_views = if input_len == 0 {
            &[]
        } else {
            // SAFETY: Caller guarantees `input_ptr` is valid for `input_len` views.
            unsafe { std::slice::from_raw_parts(input_ptr, input_len) }
        };
        let out_views = if output_len == 0 {
            &[]
        } else {
            // SAFETY: Caller guarantees `output_ptr` is valid for `output_len` views.
            unsafe { std::slice::from_raw_parts(output_ptr, output_len) }
        };
        let mut ins = Vec::with_capacity(input_len);
        for v in in_views {
            // SAFETY: Each view holds valid UTF-8 for this call.
            match unsafe { read_str(v.ptr, v.len) } {
                Ok(s) => ins.push(s),
                Err(e) => return e,
            }
        }
        let mut outs = Vec::with_capacity(output_len);
        for v in out_views {
            // SAFETY: Each view holds valid UTF-8 for this call.
            match unsafe { read_str(v.ptr, v.len) } {
                Ok(s) => outs.push(s),
                Err(e) => return e,
            }
        }
        let flags = crate::clarify_guard::kept(&ins, &outs);
        if input_len > 0 {
            // SAFETY: `out_flags` was checked non-null and caller guarantees capacity `input_len`.
            let dst = unsafe { std::slice::from_raw_parts_mut(out_flags, input_len) };
            for (d, f) in dst.iter_mut().zip(flags) {
                *d = u8::from(f);
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `text_ptr`/`text_len` must be valid UTF-8 (or null with len 0); `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_digits(
    text_ptr: *const u8,
    text_len: usize,
    out: *mut SaysoStrList,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `text_ptr`/`text_len` is valid UTF-8.
        let text = match unsafe { read_str(text_ptr, text_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let list = crate::clarify_guard::digits(text);
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoStrList::from_vec(list) };
        SAYSO_OK
    })
}

/// # Safety
/// `text_ptr`/`text_len` must be valid UTF-8 (or null with len 0); `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_names(
    text_ptr: *const u8,
    text_len: usize,
    out: *mut SaysoStrList,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `text_ptr`/`text_len` is valid UTF-8.
        let text = match unsafe { read_str(text_ptr, text_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let list = crate::clarify_guard::names(text);
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoStrList::from_vec(list) };
        SAYSO_OK
    })
}

/// # Safety
/// `reply_ptr`/`reply_len` must be valid UTF-8 (or null with len 0); `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_clean(
    reply_ptr: *const u8,
    reply_len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        // SAFETY: Caller guarantees `reply_ptr`/`reply_len` is valid UTF-8.
        let reply = match unsafe { read_str(reply_ptr, reply_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let res = crate::clarify_guard::clean(reply);
        // SAFETY: `write_buf` checks `out` for null before writing.
        unsafe { write_buf(out, res) }
    })
}

/// # Safety
/// `reply_ptr`/`reply_len` and `input_ptr`/`input_len` must be valid UTF-8;
/// `out_accepted`, `out_text`, and `out_reason` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_clarify_verdict(
    reply_ptr: *const u8,
    reply_len: usize,
    input_ptr: *const u8,
    input_len: usize,
    out_accepted: *mut bool,
    out_text: *mut SaysoBuf,
    out_reason: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out_accepted.is_null() || out_text.is_null() || out_reason.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees `reply_ptr`/`reply_len` is valid UTF-8.
        let reply = match unsafe { read_str(reply_ptr, reply_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: Caller guarantees `input_ptr`/`input_len` is valid UTF-8.
        let input = match unsafe { read_str(input_ptr, input_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let (text, reason) = crate::clarify_guard::verdict(reply, input);
        // SAFETY: All output pointers were checked non-null.
        unsafe {
            match text {
                Some(t) => {
                    *out_accepted = true;
                    *out_text = SaysoBuf::from_string(t);
                }
                None => {
                    *out_accepted = false;
                    *out_text = SaysoBuf::empty();
                }
            }
            *out_reason = SaysoBuf::from_string(reason);
        }
        SAYSO_OK
    })
}

/// # Safety
/// `out_has` and `out_mask` must be valid writable pointers.
#[no_mangle]
pub unsafe extern "C" fn sayso_shortcut_device_mask(
    key_code: u16,
    out_has: *mut bool,
    out_mask: *mut usize,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_mask.is_null() {
            return SAYSO_ERR_NULL;
        }
        match crate::shortcut::device_mask(key_code) {
            Some(m) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_mask = m;
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_mask = 0;
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `out_has` and `out_mask` must be valid writable pointers.
#[no_mangle]
pub unsafe extern "C" fn sayso_shortcut_device_pair_mask(
    key_code: u16,
    out_has: *mut bool,
    out_mask: *mut usize,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_mask.is_null() {
            return SAYSO_ERR_NULL;
        }
        match crate::shortcut::device_pair_mask(key_code) {
            Some(m) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_mask = m;
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_mask = 0;
                }
            }
        }
        SAYSO_OK
    })
}

#[no_mangle]
pub extern "C" fn sayso_shortcut_is_key_down(
    key_code: u16,
    raw_flags: usize,
    generic_flag_present: bool,
) -> bool {
    crate::shortcut::is_key_down(key_code, raw_flags, generic_flag_present)
}

#[no_mangle]
pub extern "C" fn sayso_gesture_new() -> crate::shortcut::TapGesture {
    crate::shortcut::TapGesture::new()
}

/// # Safety
/// `gesture` must be a valid writable pointer to `TapGesture`.
#[no_mangle]
pub unsafe extern "C" fn sayso_gesture_is_pressed(
    gesture: *const crate::shortcut::TapGesture,
) -> bool {
    if gesture.is_null() {
        return false;
    }
    // SAFETY: `gesture` was checked non-null.
    unsafe { (*gesture).is_pressed() }
}

/// # Safety
/// `gesture` must be a valid writable pointer to `TapGesture`.
#[no_mangle]
pub unsafe extern "C" fn sayso_gesture_trigger_down(
    gesture: *mut crate::shortcut::TapGesture,
    t: f64,
    has_key_code: bool,
    key_code: u16,
    active: bool,
) -> u8 {
    if gesture.is_null() {
        return crate::shortcut::GestureOutput::None as u8;
    }
    let kc = if has_key_code { Some(key_code) } else { None };
    // SAFETY: `gesture` was checked non-null and is exclusively borrowed for this call.
    unsafe { (*gesture).trigger_down(t, kc, active) as u8 }
}

/// # Safety
/// `gesture` must be a valid writable pointer to `TapGesture`.
#[no_mangle]
pub unsafe extern "C" fn sayso_gesture_trigger_up(
    gesture: *mut crate::shortcut::TapGesture,
    t: f64,
    active: bool,
) -> u8 {
    if gesture.is_null() {
        return crate::shortcut::GestureOutput::None as u8;
    }
    // SAFETY: `gesture` was checked non-null and is exclusively borrowed for this call.
    unsafe { (*gesture).trigger_up(t, active) as u8 }
}

/// # Safety
/// `gesture` must be a valid writable pointer to `TapGesture`.
#[no_mangle]
pub unsafe extern "C" fn sayso_gesture_other_input(
    gesture: *mut crate::shortcut::TapGesture,
) -> u8 {
    if gesture.is_null() {
        return crate::shortcut::GestureOutput::None as u8;
    }
    // SAFETY: `gesture` was checked non-null and is exclusively borrowed for this call.
    unsafe { (*gesture).other_input() as u8 }
}

/// # Safety
/// `gesture` must be a valid writable pointer to `TapGesture`.
#[no_mangle]
pub unsafe extern "C" fn sayso_gesture_hold_check(
    gesture: *mut crate::shortcut::TapGesture,
    t: f64,
    active: bool,
) -> u8 {
    if gesture.is_null() {
        return crate::shortcut::GestureOutput::None as u8;
    }
    // SAFETY: `gesture` was checked non-null and is exclusively borrowed for this call.
    unsafe { (*gesture).hold_check(t, active) as u8 }
}

/// # Safety
/// `gesture` must be a valid writable pointer to `TapGesture`.
#[no_mangle]
pub unsafe extern "C" fn sayso_gesture_reset(gesture: *mut crate::shortcut::TapGesture) {
    if !gesture.is_null() {
        // SAFETY: `gesture` was checked non-null and is exclusively borrowed for this call.
        unsafe { (*gesture).reset() };
    }
}

#[no_mangle]
pub extern "C" fn sayso_stats_saved_seconds(words: i64, seconds: f64) -> f64 {
    crate::statistics::saved_seconds(words, seconds)
}

/// # Safety
/// `folder_ptr`/`folder_len` and `text_ptr`/`text_len` must be valid UTF-8.
#[no_mangle]
pub unsafe extern "C" fn sayso_draft_save(
    folder_ptr: *const u8,
    folder_len: usize,
    text_ptr: *const u8,
    text_len: usize,
) -> i32 {
    guard(|| {
        // SAFETY: Caller guarantees valid UTF-8 folder path.
        let folder = match unsafe { read_str(folder_ptr, folder_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: Caller guarantees valid UTF-8 text.
        let text = match unsafe { read_str(text_ptr, text_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        crate::draft::save(std::path::Path::new(folder), text);
        SAYSO_OK
    })
}

/// # Safety
/// `folder_ptr`/`folder_len` must be valid UTF-8.
#[no_mangle]
pub unsafe extern "C" fn sayso_draft_clear(folder_ptr: *const u8, folder_len: usize) -> i32 {
    guard(|| {
        // SAFETY: Caller guarantees valid UTF-8 folder path.
        let folder = match unsafe { read_str(folder_ptr, folder_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        crate::draft::clear(std::path::Path::new(folder));
        SAYSO_OK
    })
}

/// # Safety
/// `folder_ptr`/`folder_len` must be valid UTF-8.
#[no_mangle]
pub unsafe extern "C" fn sayso_draft_keep_interrupted(
    folder_ptr: *const u8,
    folder_len: usize,
) -> i32 {
    guard(|| {
        // SAFETY: Caller guarantees valid UTF-8 folder path.
        let folder = match unsafe { read_str(folder_ptr, folder_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        crate::draft::keep_interrupted(std::path::Path::new(folder));
        SAYSO_OK
    })
}

/// # Safety
/// `folder_ptr`/`folder_len` must be valid UTF-8; `out_has` and `out_text` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_draft_recoverable(
    folder_ptr: *const u8,
    folder_len: usize,
    out_has: *mut bool,
    out_text: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_text.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8 folder path.
        let folder = match unsafe { read_str(folder_ptr, folder_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        match crate::draft::recoverable(std::path::Path::new(folder)) {
            Some(text) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_text = SaysoBuf::from_string(text);
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_text = SaysoBuf::empty();
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `folder_ptr`/`folder_len` must be valid UTF-8.
#[no_mangle]
pub unsafe extern "C" fn sayso_draft_clear_recoverable(
    folder_ptr: *const u8,
    folder_len: usize,
) -> i32 {
    guard(|| {
        // SAFETY: Caller guarantees valid UTF-8 folder path.
        let folder = match unsafe { read_str(folder_ptr, folder_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        crate::draft::clear_recoverable(std::path::Path::new(folder));
        SAYSO_OK
    })
}

/// # Safety
/// `model_ptr`/`model_len` must be valid UTF-8.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_is_streaming_model(
    model_ptr: *const u8,
    model_len: usize,
    out: *mut bool,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8.
        let model = match unsafe { read_str(model_ptr, model_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::foundry_config::is_streaming_model(model) };
        SAYSO_OK
    })
}

/// # Safety
/// `model_ptr`/`model_len` must be valid UTF-8; `out_proto` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_protocol_for_deployment(
    model_ptr: *const u8,
    model_len: usize,
    out_proto: *mut u8,
) -> i32 {
    guard(|| {
        if out_proto.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8.
        let model = match unsafe { read_str(model_ptr, model_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out_proto` was checked non-null.
        unsafe { *out_proto = crate::foundry_config::protocol_for_deployment(model) as u8 };
        SAYSO_OK
    })
}

/// # Safety
/// `input_ptr`/`input_len` must be valid UTF-8; `out_has` and `out_name` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_deployment_name(
    input_ptr: *const u8,
    input_len: usize,
    out_has: *mut bool,
    out_name: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_name.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8.
        let input = match unsafe { read_str(input_ptr, input_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        match crate::foundry_config::deployment_name(input) {
            Some(name) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_name = SaysoBuf::from_string(name);
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_name = SaysoBuf::empty();
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `host_ptr`/`host_len` and `suffix_ptr`/`suffix_len` must be valid UTF-8; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_has_non_empty_subdomain(
    host_ptr: *const u8,
    host_len: usize,
    suffix_ptr: *const u8,
    suffix_len: usize,
    out: *mut bool,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8.
        let host = match unsafe { read_str(host_ptr, host_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: Caller guarantees valid UTF-8.
        let suffix = match unsafe { read_str(suffix_ptr, suffix_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::foundry_config::has_non_empty_subdomain(host, suffix) };
        SAYSO_OK
    })
}

/// # Safety
/// `scheme`, `host`, and `path` must be valid UTF-8 slices; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_is_allowed_azure_url(
    scheme_ptr: *const u8,
    scheme_len: usize,
    host_ptr: *const u8,
    host_len: usize,
    path_ptr: *const u8,
    path_len: usize,
    out: *mut bool,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8 for scheme, host, and path.
        let scheme = match unsafe { read_str(scheme_ptr, scheme_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let host = match unsafe { read_str(host_ptr, host_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let path = match unsafe { read_str(path_ptr, path_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::foundry_config::is_allowed_azure_url(scheme, host, path) };
        SAYSO_OK
    })
}

/// # Safety
/// `model_ptr`/`model_len` must be valid UTF-8; `cap_kv_ptr`/`cap_kv_len` (even count of `[k0, v0, ...]`) must be valid views; `out` writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_is_stt_deployment(
    model_ptr: *const u8,
    model_len: usize,
    cap_kv_ptr: *const SaysoStrView,
    cap_kv_len: usize,
    out: *mut bool,
) -> i32 {
    guard(|| {
        if out.is_null() || (cap_kv_len > 0 && cap_kv_ptr.is_null()) {
            return SAYSO_ERR_NULL;
        }
        if !cap_kv_len.is_multiple_of(2) {
            return SAYSO_ERR_INVALID_ARG;
        }
        // SAFETY: Caller guarantees valid UTF-8.
        let model = match unsafe { read_str(model_ptr, model_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let views = if cap_kv_len == 0 {
            &[]
        } else {
            // SAFETY: Caller guarantees `cap_kv_ptr` is valid for `cap_kv_len` views.
            unsafe { std::slice::from_raw_parts(cap_kv_ptr, cap_kv_len) }
        };
        let mut caps = Vec::with_capacity(cap_kv_len / 2);
        let (pairs, _) = views.as_chunks::<2>();
        for pair in pairs {
            // SAFETY: Each view points to valid UTF-8.
            let k = match unsafe { read_str(pair[0].ptr, pair[0].len) } {
                Ok(s) => s.to_string(),
                Err(e) => return e,
            };
            let v = match unsafe { read_str(pair[1].ptr, pair[1].len) } {
                Ok(s) => s.to_string(),
                Err(e) => return e,
            };
            caps.push((k, v));
        }
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::foundry_config::is_stt_deployment(model, &caps) };
        SAYSO_OK
    })
}

/// # Safety
/// `input_ptr`/`input_len` must be valid UTF-8; `out_has` and `out_name` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_resource_name(
    input_ptr: *const u8,
    input_len: usize,
    out_has: *mut bool,
    out_name: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_name.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8.
        let input = match unsafe { read_str(input_ptr, input_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        match crate::foundry_config::resource_name(input) {
            Some(name) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_name = SaysoBuf::from_string(name);
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_name = SaysoBuf::empty();
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`len` must be readable floats; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_pcm16(
    samples: *const f32,
    len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable float slice.
        let src = match unsafe { read_f32s(samples, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoBuf::from_vec(crate::foundry_config::pcm16(src)) };
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`len` must be readable floats; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_wav(
    samples: *const f32,
    len: usize,
    sample_rate: u32,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable float slice.
        let src = match unsafe { read_f32s(samples, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoBuf::from_vec(crate::foundry_config::wav(src, sample_rate)) };
        SAYSO_OK
    })
}

/// # Safety
/// `wav_ptr`/`wav_len`, `def_ptr`/`def_len`, `boundary_ptr`/`boundary_len` must be readable; `out` writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_multipart(
    wav_ptr: *const u8,
    wav_len: usize,
    def_ptr: *const u8,
    def_len: usize,
    boundary_ptr: *const u8,
    boundary_len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid readable byte/UTF-8 slices.
        let wav_b = match unsafe { read_bytes(wav_ptr, wav_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        let def_b = match unsafe { read_bytes(def_ptr, def_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        let boundary = match unsafe { read_str(boundary_ptr, boundary_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoBuf::from_vec(crate::foundry_config::multipart(wav_b, def_b, boundary)) };
        SAYSO_OK
    })
}

/// # Safety
/// `wav_ptr`/`wav_len`, optional `lang_ptr`/`lang_len`, `boundary_ptr`/`boundary_len` must be readable; `out` writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_openai_multipart(
    wav_ptr: *const u8,
    wav_len: usize,
    has_lang: bool,
    lang_ptr: *const u8,
    lang_len: usize,
    boundary_ptr: *const u8,
    boundary_len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid readable byte/UTF-8 slices.
        let wav_b = match unsafe { read_bytes(wav_ptr, wav_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        let lang = if has_lang {
            match unsafe { read_str(lang_ptr, lang_len) } {
                Ok(s) => Some(s),
                Err(e) => return e,
            }
        } else {
            None
        };
        let boundary = match unsafe { read_str(boundary_ptr, boundary_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe {
            *out = SaysoBuf::from_vec(crate::foundry_config::openai_multipart(
                wav_b, lang, boundary,
            ));
        }
        SAYSO_OK
    })
}

/// # Safety
/// `model_ptr`/`model_len` must be valid UTF-8; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_definition(
    model_ptr: *const u8,
    model_len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8.
        let model = match unsafe { read_str(model_ptr, model_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = SaysoBuf::from_vec(crate::foundry_config::definition_json(model)) };
        SAYSO_OK
    })
}

/// # Safety
/// `model_ptr`/`model_len` and optional `lang_ptr`/`lang_len` must be valid UTF-8; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_realtime_session_update(
    model_ptr: *const u8,
    model_len: usize,
    has_lang: bool,
    lang_ptr: *const u8,
    lang_len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees valid UTF-8.
        let model = match unsafe { read_str(model_ptr, model_len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        let lang = if has_lang {
            match unsafe { read_str(lang_ptr, lang_len) } {
                Ok(s) => Some(s),
                Err(e) => return e,
            }
        } else {
            None
        };
        // SAFETY: `out` was checked non-null.
        unsafe {
            *out = SaysoBuf::from_vec(crate::foundry_config::realtime_session_update_json(
                model, lang,
            ));
        }
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`len` must be readable floats; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_realtime_audio_append(
    samples: *const f32,
    len: usize,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable float slice.
        let src = match unsafe { read_f32s(samples, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe {
            *out = SaysoBuf::from_vec(crate::foundry_config::realtime_audio_append_json(src));
        }
        SAYSO_OK
    })
}

/// # Safety
/// `data_ptr`/`data_len` must be readable bytes; output pointers must be writable.
/// `out_deployments` receives flattened 5-tuples `[name, modelName, modelVersion, format, protoCodeStr, ...]`.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_parse_deployments(
    data_ptr: *const u8,
    data_len: usize,
    out_deployments: *mut SaysoStrList,
    out_has_next: *mut bool,
    out_next_link: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out_deployments.is_null() || out_has_next.is_null() || out_next_link.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable byte slice.
        let data = match unsafe { read_bytes(data_ptr, data_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        let (deps, next) = crate::foundry_config::parse_deployments(data);
        let mut flat = Vec::with_capacity(deps.len() * 5);
        for d in deps {
            flat.push(d.name);
            flat.push(d.model_name);
            flat.push(d.model_version);
            flat.push(d.format);
            flat.push((d.proto as u8).to_string());
        }
        // SAFETY: Output pointers were checked non-null.
        unsafe {
            *out_deployments = SaysoStrList::from_vec(flat);
            match next {
                Some(nl) => {
                    *out_has_next = true;
                    *out_next_link = SaysoBuf::from_string(nl);
                }
                None => {
                    *out_has_next = false;
                    *out_next_link = SaysoBuf::empty();
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `data_ptr`/`data_len` must be readable bytes; `out_kind` and `out_payload` must be writable.
/// `out_kind`: 0=none, 1=sessionCreated, 2=sessionUpdated, 3=bufferCommitted, 4=delta, 5=intermediate, 6=completed, 7=failed, 8=ignored.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_parse_realtime_event(
    data_ptr: *const u8,
    data_len: usize,
    out_kind: *mut u8,
    out_payload: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out_kind.is_null() || out_payload.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable byte slice.
        let data = match unsafe { read_bytes(data_ptr, data_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        let (kind, payload) = match crate::foundry_config::parse_realtime_event(data) {
            None => (0u8, SaysoBuf::empty()),
            Some(crate::foundry_config::RealtimeEvent::SessionCreated) => (1, SaysoBuf::empty()),
            Some(crate::foundry_config::RealtimeEvent::SessionUpdated) => (2, SaysoBuf::empty()),
            Some(crate::foundry_config::RealtimeEvent::BufferCommitted) => (3, SaysoBuf::empty()),
            Some(crate::foundry_config::RealtimeEvent::Delta(s)) => (4, SaysoBuf::from_string(s)),
            Some(crate::foundry_config::RealtimeEvent::Intermediate(s)) => {
                (5, SaysoBuf::from_string(s))
            }
            Some(crate::foundry_config::RealtimeEvent::Completed(s)) => {
                (6, SaysoBuf::from_string(s))
            }
            Some(crate::foundry_config::RealtimeEvent::Failed(s)) => (7, SaysoBuf::from_string(s)),
            Some(crate::foundry_config::RealtimeEvent::Ignored(s)) => {
                (8, SaysoBuf::from_string(s))
            }
        };
        // SAFETY: Output pointers were checked non-null.
        unsafe {
            *out_kind = kind;
            *out_payload = payload;
        }
        SAYSO_OK
    })
}

/// # Safety
/// `data_ptr`/`data_len` must be readable bytes; `out_has` and `out_text` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_transcript_from_response(
    data_ptr: *const u8,
    data_len: usize,
    out_has: *mut bool,
    out_text: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_text.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable byte slice.
        let data = match unsafe { read_bytes(data_ptr, data_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        match crate::foundry_config::transcript_from_response(data) {
            Some(t) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_text = SaysoBuf::from_string(t);
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_text = SaysoBuf::empty();
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `data_ptr`/`data_len` must be readable bytes; `out_has` and `out_text` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_openai_transcript_from_response(
    data_ptr: *const u8,
    data_len: usize,
    out_has: *mut bool,
    out_text: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        if out_has.is_null() || out_text.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable byte slice.
        let data = match unsafe { read_bytes(data_ptr, data_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        match crate::foundry_config::openai_transcript_from_response(data) {
            Some(t) => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = true;
                    *out_text = SaysoBuf::from_string(t);
                }
            }
            None => {
                // SAFETY: Output pointers were checked non-null.
                unsafe {
                    *out_has = false;
                    *out_text = SaysoBuf::empty();
                }
            }
        }
        SAYSO_OK
    })
}

/// # Safety
/// `body_ptr`/`body_len` must be readable bytes; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_foundry_error_reason(
    status: i32,
    body_ptr: *const u8,
    body_len: usize,
    proto: u8,
    out: *mut SaysoBuf,
) -> i32 {
    guard(|| {
        let Some(p) = crate::foundry_config::FoundryProto::from_u8(proto) else {
            return SAYSO_ERR_INVALID_ARG;
        };
        // SAFETY: Caller guarantees readable byte slice.
        let body = match unsafe { read_bytes(body_ptr, body_len) } {
            Ok(b) => b,
            Err(e) => return e,
        };
        let reason = crate::foundry_config::error_reason(status, body, p);
        // SAFETY: `write_buf` checks `out` for null before writing.
        unsafe { write_buf(out, reason) }
    })
}

/// # Safety
/// `samples`/`len` must be readable floats; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_rms(
    samples: *const f32,
    len: usize,
    out: *mut f32,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable float slice.
        let src = match unsafe { read_f32s(samples, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::audio_prep::frame_rms(src) };
        SAYSO_OK
    })
}

/// # Safety
/// `samples`/`len` must be readable floats; `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn sayso_audio_peak_level(
    samples: *const f32,
    len: usize,
    out: *mut f32,
) -> i32 {
    guard(|| {
        if out.is_null() {
            return SAYSO_ERR_NULL;
        }
        // SAFETY: Caller guarantees readable float slice.
        let src = match unsafe { read_f32s(samples, len) } {
            Ok(s) => s,
            Err(e) => return e,
        };
        // SAFETY: `out` was checked non-null.
        unsafe { *out = crate::audio_prep::peak_level(src) };
        SAYSO_OK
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
