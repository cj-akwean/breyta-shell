//! Shows the finished PDF in File Explorer.
//!
//! `SHOpenFolderAndSelectItems` reuses the Explorer window that is already open
//! on the folder, or opens one when it is not. The call runs on the conversion
//! worker, which keeps its COM apartment alive for exactly this reason.

use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use std::ptr;
use std::time::Duration;

use windows::Win32::Foundation::E_FAIL;
use windows::Win32::System::Com::IBindCtx;
use windows::Win32::UI::Shell::Common::ITEMIDLIST;
use windows::Win32::UI::Shell::{
    ILCreateFromPathW, ILFindLastID, ILFree, SHChangeNotify, SHOpenFolderAndSelectItems,
    SHParseDisplayName, SHCNE_CREATE, SHCNF_PATHW,
};
use windows_core::{Error, PCWSTR};

use crate::util::debug_log;

/// Highlights `file` in Explorer, retrying once in case the shell has not yet
/// noticed the new file.
pub(crate) fn select_in_explorer(file: &Path) {
    notify_created(file);

    if open_and_select(file).is_err() {
        std::thread::sleep(Duration::from_millis(150));
        if open_and_select(file).is_err() {
            debug_log("breyta: could not select the new pdf in explorer");
        }
    }
}

fn notify_created(file: &Path) {
    let wide = wide_path(file);
    // SAFETY: `wide` is a NUL-terminated path that outlives the call, and
    // `SHCNF_PATHW` tells the shell to read it as such.
    unsafe {
        SHChangeNotify(SHCNE_CREATE, SHCNF_PATHW, Some(wide.as_ptr().cast()), None);
    }
}

fn open_and_select(file: &Path) -> windows_core::Result<()> {
    let Some(parent) = file.parent().filter(|path| !path.as_os_str().is_empty()) else {
        return Err(Error::from_hresult(E_FAIL));
    };

    let folder = Pidl::parse(parent)?;
    let full = Pidl::from_path(file)?;

    // SAFETY: `full` stays alive for the call; the returned child pointer is
    // borrowed from it and must not be freed.
    let child: *const ITEMIDLIST = unsafe { ILFindLastID(full.as_ptr()) };
    if child.is_null() {
        return Err(Error::from_hresult(E_FAIL));
    }

    // SAFETY: both PIDLs are valid and outlive the call; one child is selected.
    unsafe { SHOpenFolderAndSelectItems(folder.as_ptr(), Some(&[child]), 0) }
}

/// Owns a PIDL allocated by the shell and frees it with `ILFree`.
struct Pidl(*mut ITEMIDLIST);

impl Pidl {
    fn from_path(path: &Path) -> windows_core::Result<Self> {
        let wide = wide_path(path);
        // SAFETY: `wide` is NUL-terminated and outlives the call. The result is
        // a PIDL this guard owns.
        let pidl = unsafe { ILCreateFromPathW(PCWSTR(wide.as_ptr())) };
        Self::new(pidl)
    }

    fn parse(path: &Path) -> windows_core::Result<Self> {
        let wide = wide_path(path);
        let mut pidl: *mut ITEMIDLIST = ptr::null_mut();

        // SAFETY: `wide` is NUL-terminated, `pidl` is a valid out-parameter, and
        // no bind context or attributes are requested.
        unsafe {
            SHParseDisplayName(PCWSTR(wide.as_ptr()), None::<&IBindCtx>, &mut pidl, 0, None)?;
        }

        Self::new(pidl)
    }

    fn new(pidl: *mut ITEMIDLIST) -> windows_core::Result<Self> {
        if pidl.is_null() {
            Err(Error::from_hresult(E_FAIL))
        } else {
            Ok(Self(pidl))
        }
    }

    fn as_ptr(&self) -> *const ITEMIDLIST {
        self.0
    }
}

impl Drop for Pidl {
    fn drop(&mut self) {
        // SAFETY: this guard owns the PIDL exactly once, and `ILFree` accepts
        // PIDLs from both `ILCreateFromPathW` and `SHParseDisplayName`.
        unsafe { ILFree(Some(self.0)) };
    }
}

fn wide_path(path: &Path) -> Vec<u16> {
    path.as_os_str()
        .encode_wide()
        .chain(core::iter::once(0))
        .collect()
}
