//! The `IExplorerCommand` implementation Explorer calls for the menu item.
//!
//! Every method is wrapped in a panic boundary and every failure path is silent:
//! a broken selection hides the item, and a failed invocation returns quietly.
//! Nothing here ever shows a dialog, toast, or console window.

use windows::Win32::Foundation::E_NOTIMPL;
use windows::Win32::System::Com::IBindCtx;
use windows::Win32::UI::Shell::{
    IEnumExplorerCommand, IExplorerCommand, IExplorerCommand_Impl, IShellItemArray, ECF_DEFAULT,
    ECS_ENABLED, ECS_HIDDEN,
};
use windows_core::{implement, Error, Ref, BOOL, GUID, PWSTR};

use crate::selection;
use crate::util::{debug_log, to_pwstr};
use crate::{guard, ActiveJob, LiveObject, CANONICAL_COMMAND_ID};

/// Label shown in the Windows 11 context menu. Sentence case, English-only in v1.
const TITLE: &str = "Convert to PDF";

/// Built-in Windows icon; adapts to light, dark, and high-contrast themes.
const ICON: &str = "imageres.dll,-102";

/// The command object handed to Explorer by the class factory.
#[implement(IExplorerCommand)]
pub(crate) struct ConvertToPdfCommand {
    _live: LiveObject,
}

impl ConvertToPdfCommand {
    pub(crate) fn new() -> Self {
        Self {
            _live: LiveObject::new(),
        }
    }
}

impl IExplorerCommand_Impl for ConvertToPdfCommand_Impl {
    fn GetTitle(&self, _items: Ref<'_, IShellItemArray>) -> windows_core::Result<PWSTR> {
        guard(Ok(PWSTR::null()), || to_pwstr(TITLE))
    }

    fn GetIcon(&self, _items: Ref<'_, IShellItemArray>) -> windows_core::Result<PWSTR> {
        guard(Ok(PWSTR::null()), || to_pwstr(ICON))
    }

    fn GetToolTip(&self, _items: Ref<'_, IShellItemArray>) -> windows_core::Result<PWSTR> {
        Ok(PWSTR::null())
    }

    fn GetCanonicalName(&self) -> windows_core::Result<GUID> {
        guard(Ok(CANONICAL_COMMAND_ID), || Ok(CANONICAL_COMMAND_ID))
    }

    fn GetState(
        &self,
        items: Ref<'_, IShellItemArray>,
        _slow_ok: BOOL,
    ) -> windows_core::Result<u32> {
        // A menu query must never fail, so the fallback is "hidden".
        guard(Ok(hidden()), || {
            let state = if selection::single_document(items).is_some() {
                ECS_ENABLED.0 as u32
            } else {
                hidden()
            };
            Ok(state)
        })
    }

    fn Invoke(
        &self,
        items: Ref<'_, IShellItemArray>,
        _bind_context: Ref<'_, IBindCtx>,
    ) -> windows_core::Result<()> {
        // Conversion failures stay invisible; Explorer only sees "ok".
        guard(Ok(()), || {
            let Some(document) = selection::single_document(items) else {
                return Ok(());
            };

            let job = ActiveJob::start();
            let path = document.path().to_path_buf();
            let spawned = std::thread::Builder::new()
                .name("breyta-convert".to_owned())
                .spawn(move || {
                    // Phase 4 replaces this body with Word COM automation.
                    let _job = job;
                    debug_log(&format!("breyta: queued {}", path.display()));
                });

            if spawned.is_err() {
                debug_log("breyta: worker thread could not be started");
            }

            Ok(())
        })
    }

    fn GetFlags(&self) -> windows_core::Result<u32> {
        guard(Ok(ECF_DEFAULT.0 as u32), || Ok(ECF_DEFAULT.0 as u32))
    }

    fn EnumSubCommands(&self) -> windows_core::Result<IEnumExplorerCommand> {
        // No subcommands: Explorer hides the flyout arrow.
        Err(Error::from_hresult(E_NOTIMPL))
    }
}

fn hidden() -> u32 {
    ECS_HIDDEN.0 as u32
}
