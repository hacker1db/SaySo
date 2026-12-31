#![deny(unsafe_code)]

//! Pure-Rust core for SaySo.
//!
//! Every logic module enforces `#[forbid(unsafe_code)]`. All FFI boundary code
//! lives in `ffi`, which catches panics and validates pointers/UTF-8.

#[allow(unsafe_code)]
pub mod ffi;

#[forbid(unsafe_code)]
pub mod audio_prep;

#[forbid(unsafe_code)]
pub mod clarify_guard;

#[forbid(unsafe_code)]
pub mod draft;

#[forbid(unsafe_code)]
pub mod foundry_config;

#[forbid(unsafe_code)]
pub mod shortcut;

#[forbid(unsafe_code)]
pub mod statistics;

#[forbid(unsafe_code)]
pub mod text_cleanup;

#[forbid(unsafe_code)]
pub(crate) mod unicode;

/// ABI version reported across the C FFI for smoke checks.
pub const ABI_VERSION: u32 = 1;
