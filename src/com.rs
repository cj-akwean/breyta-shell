//! Minimal late-bound COM helpers for talking to Microsoft Word.
//!
//! Word exposes no importable type library in this project, so everything goes
//! through `IDispatch`: names are resolved to DISPIDs, arguments are built as
//! `VARIANT`s, and results are read back out. The two wrappers here make that
//! safe enough to use:
//!
//! - [`Variant`] owns a `VARIANT` and clears it on drop, so `BSTR`s and interface
//!   pointers are released exactly once.
//! - [`Dispatch`] borrows an `IDispatch` and offers `get`/`put`/`call`.
//!
//! [`ComApartment`] balances `CoInitializeEx` with `CoUninitialize` on the
//! worker thread that runs the conversion.

use core::mem::ManuallyDrop;
use core::ptr;
use std::ffi::OsStr;
use std::os::windows::ffi::OsStrExt;

use windows::Win32::Foundation::VARIANT_BOOL;
use windows::Win32::System::Com::{
    CLSIDFromProgID, CoCreateInstance, CoInitializeEx, CoUninitialize, IDispatch,
    CLSCTX_LOCAL_SERVER, COINIT_APARTMENTTHREADED, DISPATCH_FLAGS, DISPATCH_METHOD,
    DISPATCH_PROPERTYGET, DISPATCH_PROPERTYPUT, DISPPARAMS,
};
use windows::Win32::System::Ole::DISPID_PROPERTYPUT;
use windows::Win32::System::Variant::{
    VariantClear, VARIANT, VT_BOOL, VT_BSTR, VT_DISPATCH, VT_I4,
};
use windows_core::{IUnknown, BSTR, GUID, PCWSTR};

/// Locale used for DISPID lookup; Word's member names are locale-independent.
const LOCALE_NEUTRAL: u32 = 0;

/// Owns a `CoInitializeEx(COINIT_APARTMENTTHREADED)` for the current thread.
pub(crate) struct ComApartment;

impl ComApartment {
    /// Initializes the current thread as a single-threaded apartment.
    ///
    /// # Errors
    ///
    /// Fails when COM cannot be initialized, including when the thread is
    /// already in a different apartment model.
    pub(crate) fn initialize() -> windows_core::Result<Self> {
        // SAFETY: `CoInitializeEx` has no preconditions beyond a valid pointer,
        // and `None` is allowed for the reserved parameter.
        unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED) }.ok()?;
        Ok(Self)
    }
}

impl Drop for ComApartment {
    fn drop(&mut self) {
        // SAFETY: balanced by the successful `CoInitializeEx` in `initialize`.
        unsafe { CoUninitialize() };
    }
}

/// An owned `VARIANT` that is cleared on drop.
#[repr(transparent)]
pub(crate) struct Variant(VARIANT);

impl Variant {
    /// A 32-bit integer variant (`VT_I4`).
    pub(crate) fn from_i32(value: i32) -> Self {
        let mut variant = VARIANT::default();
        // SAFETY: the variant is zeroed (`VT_EMPTY`), and writing `VT_I4` plus
        // the `lVal` field is the correct representation for an integer.
        unsafe {
            let inner = &mut variant.Anonymous.Anonymous;
            inner.vt = VT_I4;
            inner.Anonymous.lVal = value;
        }
        Self(variant)
    }

    /// A boolean variant (`VT_BOOL`), where `VARIANT_TRUE` is -1.
    pub(crate) fn from_bool(value: bool) -> Self {
        let mut variant = VARIANT::default();
        // SAFETY: as above; `VT_BOOL` stores a `VARIANT_BOOL` in `boolVal`.
        unsafe {
            let inner = &mut variant.Anonymous.Anonymous;
            inner.vt = VT_BOOL;
            inner.Anonymous.boolVal = VARIANT_BOOL(if value { -1 } else { 0 });
        }
        Self(variant)
    }

    /// A string variant (`VT_BSTR`) built from a Windows path.
    pub(crate) fn from_os_str(value: &OsStr) -> Self {
        let wide: Vec<u16> = value.encode_wide().collect();
        let mut variant = VARIANT::default();
        // SAFETY: `VT_BSTR` owns the `BSTR` we hand over in `ManuallyDrop`, and
        // `VariantClear` releases it when this variant is dropped.
        unsafe {
            let inner = &mut variant.Anonymous.Anonymous;
            inner.vt = VT_BSTR;
            inner.Anonymous.bstrVal = ManuallyDrop::new(BSTR::from_wide(&wide));
        }
        Self(variant)
    }

    /// Clones the `IDispatch` in a `VT_DISPATCH` variant, adding a reference.
    ///
    /// Returns `None` when the variant holds something else.
    pub(crate) fn as_dispatch(&self) -> Option<IDispatch> {
        // SAFETY: `vt` is checked before the interface field is read, and the
        // clone goes through `Clone`, which calls `AddRef`.
        unsafe {
            let inner = &*self.0.Anonymous.Anonymous;
            if inner.vt != VT_DISPATCH {
                return None;
            }
            let value: &Option<IDispatch> = &inner.Anonymous.pdispVal;
            value.clone()
        }
    }
}

impl Drop for Variant {
    fn drop(&mut self) {
        // SAFETY: this type owns `self.0` and never hands it out by value, so it
        // is cleared exactly once.
        unsafe {
            let _ = VariantClear(&mut self.0);
        }
    }
}

/// A borrowed `IDispatch` with name-based invocation helpers.
pub(crate) struct Dispatch {
    inner: IDispatch,
}

impl Dispatch {
    /// Wraps an interface that was obtained from a variant or a property.
    pub(crate) fn from_dispatch(inner: IDispatch) -> Self {
        Self { inner }
    }

    /// Creates a COM object from a ProgID through the local server.
    ///
    /// # Errors
    ///
    /// Fails when the ProgID is not registered or the server cannot start.
    pub(crate) fn create(prog_id: &str) -> windows_core::Result<Self> {
        let wide: Vec<u16> = prog_id.encode_utf16().chain(core::iter::once(0)).collect();

        // SAFETY: `wide` is NUL-terminated and outlives the call.
        let clsid = unsafe { CLSIDFromProgID(PCWSTR(wide.as_ptr())) }?;

        // SAFETY: `clsid` came from the registry lookup above.
        let inner: IDispatch =
            unsafe { CoCreateInstance(&clsid, None::<&IUnknown>, CLSCTX_LOCAL_SERVER) }?;

        Ok(Self { inner })
    }

    /// Reads a property (`DISPATCH_PROPERTYGET`).
    pub(crate) fn get(&self, name: &str) -> windows_core::Result<Variant> {
        let dispid = self.dispid(name)?;
        self.invoke(dispid, DISPATCH_PROPERTYGET, &mut [], None)
    }

    /// Writes a property (`DISPATCH_PROPERTYPUT`).
    pub(crate) fn put(&self, name: &str, value: Variant) -> windows_core::Result<()> {
        let dispid = self.dispid(name)?;
        let mut arguments = [value];
        self.invoke(
            dispid,
            DISPATCH_PROPERTYPUT,
            &mut arguments,
            Some(DISPID_PROPERTYPUT),
        )?;
        Ok(())
    }

    /// Calls a method (`DISPATCH_METHOD`) with positional arguments.
    ///
    /// `arguments` are given in natural order; COM expects them reversed, which
    /// this function handles.
    pub(crate) fn call(
        &self,
        name: &str,
        mut arguments: Vec<Variant>,
    ) -> windows_core::Result<Variant> {
        let dispid = self.dispid(name)?;
        arguments.reverse();
        self.invoke(dispid, DISPATCH_METHOD, &mut arguments, None)
    }

    fn dispid(&self, name: &str) -> windows_core::Result<i32> {
        let wide: Vec<u16> = name.encode_utf16().chain(core::iter::once(0)).collect();
        let name = PCWSTR(wide.as_ptr());
        let mut dispid = 0i32;

        // SAFETY: `name` points at a NUL-terminated string and `dispid` is a
        // valid out-parameter; a single name is resolved.
        unsafe {
            self.inner
                .GetIDsOfNames(&GUID::zeroed(), &name, 1, LOCALE_NEUTRAL, &mut dispid)
        }?;
        Ok(dispid)
    }

    fn invoke(
        &self,
        dispid: i32,
        flags: DISPATCH_FLAGS,
        arguments: &mut [Variant],
        named: Option<i32>,
    ) -> windows_core::Result<Variant> {
        let mut named_dispid = named.unwrap_or_default();
        let named_arguments = if named.is_some() {
            ptr::from_mut(&mut named_dispid)
        } else {
            ptr::null_mut()
        };

        let params = DISPPARAMS {
            rgvarg: arguments.as_mut_ptr().cast::<VARIANT>(),
            rgdispidNamedArgs: named_arguments,
            cArgs: u32::try_from(arguments.len()).unwrap_or(u32::MAX),
            cNamedArgs: u32::from(named.is_some()),
        };

        let mut result = VARIANT::default();
        // SAFETY: `params` points at `arguments` and `named_dispid`, both of
        // which outlive the call; `result` is a valid out-parameter.
        unsafe {
            self.inner.Invoke(
                dispid,
                &GUID::zeroed(),
                LOCALE_NEUTRAL,
                flags,
                &params,
                Some(&mut result),
                None,
                None,
            )?;
        }

        Ok(Variant(result))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn integer_variant_round_trips() {
        let variant = Variant::from_i32(17);
        // SAFETY: the variant was just created as VT_I4.
        let value = unsafe { variant.0.Anonymous.Anonymous.Anonymous.lVal };
        assert_eq!(value, 17);
    }

    #[test]
    fn bool_variant_uses_variant_true() {
        let variant = Variant::from_bool(true);
        // SAFETY: the variant was just created as VT_BOOL.
        let value = unsafe { variant.0.Anonymous.Anonymous.Anonymous.boolVal };
        assert_eq!(value, VARIANT_BOOL(-1));
    }

    #[test]
    fn non_dispatch_variant_has_no_dispatch() {
        assert!(Variant::from_i32(1).as_dispatch().is_none());
    }
}
