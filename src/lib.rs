//! Silent Windows 11 Explorer command that converts a single Word document to PDF.
//!
//! The crate builds a `cdylib` that Windows loads through a sparse MSIX
//! `SurrogateServer` into `dllhost.exe`. Explorer talks to it through
//! `IExplorerCommand`; the actual conversion happens on a worker thread and is
//! added in Phase 4.
//!
//! Module map:
//!
//! - [`command`] — the `IExplorerCommand` implementation Explorer calls.
//! - [`selection`] — decides whether the current selection is one `.doc`/`.docx` file.
//! - [`util`] — owned wide strings and debug-only diagnostics.
//!
//! Lifetime accounting matters here: the surrogate may unload the DLL as soon as
//! Explorer drops its last interface pointer, so [`DllCanUnloadNow`] only reports
//! `S_OK` when no object, server lock, or active job remains.

#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]
// MSVC emits LNK4104 ("export of symbol ... should be PRIVATE") for the two COM
// entry points, because rustc exports them with /EXPORT instead of dllexport.
// Both exports are mandatory for a COM in-proc server, so the warning is noise;
// silencing it keeps `-D warnings` builds clean.
#![allow(linker_messages)]

mod com;
mod command;
mod converter;
pub mod paths;
mod selection;
mod shell_select;
mod util;

use core::ffi::c_void;
use core::ptr;
use core::sync::atomic::{AtomicU32, Ordering};
use std::panic::{catch_unwind, AssertUnwindSafe};

use windows::Win32::Foundation::{
    CLASS_E_CLASSNOTAVAILABLE, CLASS_E_NOAGGREGATION, E_POINTER, E_UNEXPECTED, S_FALSE, S_OK,
};
use windows::Win32::System::Com::{IClassFactory, IClassFactory_Impl};
use windows::Win32::UI::Shell::IExplorerCommand;
use windows_core::{implement, Error, IUnknown, Interface, Ref, BOOL, GUID, HRESULT};

use crate::command::ConvertToPdfCommand;

/// CLSID of the `IExplorerCommand` implementation. Must match `AppxManifest.xml`
/// and the COM registration the package installs.
pub const CLSID_CONVERT_TO_PDF: GUID = GUID::from_u128(0x4834_2635_2425_407A_A39E_0D6D_13B5_FFD8);

/// Stable canonical name returned by `IExplorerCommand::GetCanonicalName`.
pub const CANONICAL_COMMAND_ID: GUID = GUID::from_u128(0x4B01_6FC3_D282_4083_BC2D_C132_B59D_607C);

/// Human-readable product name, used in diagnostics and package metadata.
pub const PRODUCT_NAME: &str = "Breyta Shell";

/// Name of the DLL that Windows loads into `dllhost.exe`.
pub const DLL_NAME: &str = "word2pdf_shell.dll";

/// Live COM objects owned by this DLL (`Command`, `ClassFactory`).
static LIVE_OBJECTS: AtomicU32 = AtomicU32::new(0);
/// Outstanding `IClassFactory::LockServer(TRUE)` calls.
static SERVER_LOCKS: AtomicU32 = AtomicU32::new(0);
/// Conversions currently running on a worker thread.
static ACTIVE_JOBS: AtomicU32 = AtomicU32::new(0);

/// Decrements [`LIVE_OBJECTS`] when the owning COM object is released.
///
/// A field of this type makes the accounting impossible to forget: it is created
/// in `new` and dropped exactly when the outer COM object is destroyed.
pub(crate) struct LiveObject(());

impl LiveObject {
    pub(crate) fn new() -> Self {
        LIVE_OBJECTS.fetch_add(1, Ordering::AcqRel);
        Self(())
    }
}

impl Drop for LiveObject {
    fn drop(&mut self) {
        LIVE_OBJECTS.fetch_sub(1, Ordering::AcqRel);
    }
}

/// Marks a conversion as in flight so the DLL cannot be unloaded mid-job.
pub(crate) struct ActiveJob(());

impl ActiveJob {
    pub(crate) fn start() -> Self {
        ACTIVE_JOBS.fetch_add(1, Ordering::AcqRel);
        Self(())
    }
}

impl Drop for ActiveJob {
    fn drop(&mut self) {
        ACTIVE_JOBS.fetch_sub(1, Ordering::AcqRel);
    }
}

/// # Safety
///
/// COM entry point. `rclsid`, `riid`, and `ppv` must either be null or point to
/// memory that is valid for the duration of the call, matching the
/// `DllGetClassObject` contract.
#[no_mangle]
pub unsafe extern "system" fn DllGetClassObject(
    rclsid: *const GUID,
    riid: *const GUID,
    ppv: *mut *mut c_void,
) -> HRESULT {
    // SAFETY: forwarded contract from this function's own `# Safety` section.
    let result = unsafe { get_class_object(rclsid, riid, ppv) };
    result.unwrap_or(E_UNEXPECTED)
}

unsafe fn get_class_object(
    rclsid: *const GUID,
    riid: *const GUID,
    ppv: *mut *mut c_void,
) -> core::result::Result<HRESULT, Box<dyn core::any::Any + Send>> {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: the caller guarantees these pointers are null or valid.
        unsafe {
            if ppv.is_null() {
                return E_POINTER;
            }
            *ppv = ptr::null_mut();
            if rclsid.is_null() || riid.is_null() {
                return E_POINTER;
            }
            if *rclsid != CLSID_CONVERT_TO_PDF {
                return CLASS_E_CLASSNOTAVAILABLE;
            }

            let factory: IClassFactory = ClassFactory::new().into();
            factory.query(riid, ppv)
        }
    }))
}

/// Returns `S_OK` only when nothing in this DLL is still in use.
#[no_mangle]
pub extern "system" fn DllCanUnloadNow() -> HRESULT {
    let busy = LIVE_OBJECTS.load(Ordering::Acquire) != 0
        || SERVER_LOCKS.load(Ordering::Acquire) != 0
        || ACTIVE_JOBS.load(Ordering::Acquire) != 0;

    if busy {
        S_FALSE
    } else {
        S_OK
    }
}

#[implement(IClassFactory)]
struct ClassFactory {
    _live: LiveObject,
}

impl ClassFactory {
    fn new() -> Self {
        Self {
            _live: LiveObject::new(),
        }
    }
}

impl IClassFactory_Impl for ClassFactory_Impl {
    fn CreateInstance(
        &self,
        punkouter: Ref<'_, IUnknown>,
        riid: *const GUID,
        ppvobject: *mut *mut c_void,
    ) -> windows_core::Result<()> {
        // SAFETY: COM guarantees `riid` and `ppvobject` follow the
        // `IClassFactory::CreateInstance` contract.
        unsafe {
            if ppvobject.is_null() || riid.is_null() {
                return Err(Error::from_hresult(E_POINTER));
            }
            *ppvobject = ptr::null_mut();
            if !punkouter.is_null() {
                return Err(Error::from_hresult(CLASS_E_NOAGGREGATION));
            }

            let command: IExplorerCommand = ConvertToPdfCommand::new().into();
            command.query(riid, ppvobject).ok()
        }
    }

    fn LockServer(&self, flock: BOOL) -> windows_core::Result<()> {
        if flock.as_bool() {
            SERVER_LOCKS.fetch_add(1, Ordering::AcqRel);
        } else {
            // Saturate instead of wrapping if a caller over-releases.
            let mut locks = SERVER_LOCKS.load(Ordering::Acquire);
            while locks > 0 {
                match SERVER_LOCKS.compare_exchange_weak(
                    locks,
                    locks - 1,
                    Ordering::AcqRel,
                    Ordering::Acquire,
                ) {
                    Ok(_) => break,
                    Err(actual) => locks = actual,
                }
            }
        }
        Ok(())
    }
}

/// Keeps the panic boundary honest: every COM method funnels through here so a
/// panic becomes an ordinary error instead of unwinding into Explorer.
pub(crate) fn guard<T>(
    fallback: windows_core::Result<T>,
    body: impl FnOnce() -> windows_core::Result<T>,
) -> windows_core::Result<T> {
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(result) => result,
        Err(_) => fallback,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn live_object_counter_returns_to_zero() {
        assert_eq!(LIVE_OBJECTS.load(Ordering::Acquire), 0);
        {
            let _object = LiveObject::new();
            assert_eq!(LIVE_OBJECTS.load(Ordering::Acquire), 1);
        }
        assert_eq!(LIVE_OBJECTS.load(Ordering::Acquire), 0);
    }

    #[test]
    fn active_job_counter_returns_to_zero() {
        assert_eq!(ACTIVE_JOBS.load(Ordering::Acquire), 0);
        {
            let _job = ActiveJob::start();
            assert_eq!(ACTIVE_JOBS.load(Ordering::Acquire), 1);
        }
        assert_eq!(ACTIVE_JOBS.load(Ordering::Acquire), 0);
    }
}
