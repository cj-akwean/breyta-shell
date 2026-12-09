//! Wide-string and diagnostics helpers shared by the COM layers.
//!
//! Everything here is deliberately small: the DLL only needs to hand
//! NUL-terminated UTF-16 to the shell, read back the shell's UTF-16, and emit
//! debug-build diagnostics. There is no logging in release builds.

use core::mem::size_of;
use core::ptr;
use std::ffi::OsString;
use std::os::windows::ffi::OsStringExt;
use std::path::PathBuf;

use windows::Win32::Foundation::E_OUTOFMEMORY;
use windows::Win32::System::Com::{CoTaskMemAlloc, CoTaskMemFree};
use windows_core::{Error, PWSTR};

/// Copies `value` into a `CoTaskMemAlloc` buffer the caller hands to the shell.
///
/// The shell owns the returned buffer and frees it with `CoTaskMemFree`.
///
/// # Errors
///
/// Returns `E_OUTOFMEMORY` when the allocator fails.
pub(crate) fn to_pwstr(value: &str) -> windows_core::Result<PWSTR> {
    let wide: Vec<u16> = value.encode_utf16().chain(core::iter::once(0)).collect();
    let bytes = wide.len() * size_of::<u16>();

    // SAFETY: `bytes` is non-zero because of the trailing NUL. The call either
    // returns null or a block of at least `bytes` writable bytes.
    let buffer = unsafe { CoTaskMemAlloc(bytes) }.cast::<u16>();
    if buffer.is_null() {
        return Err(Error::from_hresult(E_OUTOFMEMORY));
    }

    // SAFETY: `buffer` is a fresh block of `bytes` and `wide` holds exactly
    // `wide.len()` elements, so the ranges cannot overlap.
    unsafe { ptr::copy_nonoverlapping(wide.as_ptr(), buffer, wide.len()) };

    Ok(PWSTR(buffer))
}

/// Owns a wide string allocated by the shell and frees it on drop.
///
/// Wrap results from APIs such as `IShellItem::GetDisplayName` so early returns
/// cannot leak the `CoTaskMemAlloc` buffer.
pub(crate) struct OwnedPwstr(PWSTR);

impl OwnedPwstr {
    /// Takes ownership of a shell-allocated, NUL-terminated string.
    pub(crate) fn new(ptr: PWSTR) -> Self {
        Self(ptr)
    }

    /// Returns the string as a `PathBuf`, preserving non-UTF-16-encodable units.
    pub(crate) fn to_path(&self) -> Option<PathBuf> {
        if self.0.is_null() {
            return None;
        }
        // SAFETY: the pointer came from a Win32 API that returns a
        // NUL-terminated UTF-16 buffer owned by this guard.
        let wide = unsafe { self.0.as_wide() };
        Some(PathBuf::from(OsString::from_wide(wide)))
    }
}

impl Drop for OwnedPwstr {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: the buffer was allocated with `CoTaskMemAlloc` by the API
            // that produced it, and this guard owns it exactly once.
            unsafe { CoTaskMemFree(Some(self.0 .0.cast())) };
        }
    }
}

/// Emits a message to a debugger in debug builds.
///
/// Release builds compile this to nothing: the product writes no logs.
#[cfg(debug_assertions)]
pub(crate) fn debug_log(message: &str) {
    use windows::Win32::System::Diagnostics::Debug::OutputDebugStringW;
    use windows_core::PCWSTR;

    let wide: Vec<u16> = message.encode_utf16().chain(core::iter::once(0)).collect();
    // SAFETY: `wide` is NUL-terminated and lives for the duration of the call.
    unsafe { OutputDebugStringW(PCWSTR(wide.as_ptr())) };
}

/// Emits a message to a debugger in debug builds.
#[cfg(not(debug_assertions))]
pub(crate) fn debug_log(_message: &str) {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn to_pwstr_round_trips_unicode() {
        let wide = to_pwstr("Convert to PDF – ünïcode").unwrap();
        // SAFETY: the buffer is NUL-terminated and owned by us here.
        let text = unsafe { wide.to_string() }.unwrap();
        assert_eq!(text, "Convert to PDF – ünïcode");
        // SAFETY: we own the buffer and release it exactly once.
        unsafe { CoTaskMemFree(Some(wide.0.cast())) };
    }

    #[test]
    fn owned_pwstr_reports_null() {
        let guard = OwnedPwstr::new(PWSTR::null());
        assert!(guard.to_path().is_none());
    }
}
