//! Decides whether an Explorer selection is a single supported Word document.
//!
//! Explorer hands `IExplorerCommand` methods an `IShellItemArray`. The menu item
//! must be visible for exactly one `.doc` or `.docx` file and hidden for
//! everything else, so all of that policy lives in one place.

use std::path::{Path, PathBuf};

use windows::Win32::System::SystemServices::SFGAO_FOLDER;
use windows::Win32::UI::Shell::{IShellItem, IShellItemArray, SIGDN_FILESYSPATH};
use windows_core::Ref;

use crate::util::{debug_log, OwnedPwstr};

/// A single Word document selected in File Explorer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SelectedDocument {
    path: PathBuf,
}

impl SelectedDocument {
    /// Filesystem path of the document to convert.
    pub(crate) fn path(&self) -> &Path {
        &self.path
    }
}

/// Returns the selected document when the selection is exactly one `.doc` or
/// `.docx` file.
///
/// Returns `None` for empty selections, multi-selections, folders, other file
/// types, and any failure while reading the selection. Callers treat `None` as
/// "hide the menu item", which keeps menu queries from ever failing.
pub(crate) fn single_document(items: Ref<'_, IShellItemArray>) -> Option<SelectedDocument> {
    let items = items.as_ref()?;

    // SAFETY: `items` is a live shell interface for the duration of the call.
    let count = unsafe { items.GetCount() }.ok()?;
    if count != 1 {
        return None;
    }

    // SAFETY: the count above is one, so index zero exists.
    let item = unsafe { items.GetItemAt(0) }.ok()?;

    if is_folder(&item) {
        return None;
    }

    // SAFETY: `item` is a live shell interface for the duration of the call.
    let display_name = unsafe { item.GetDisplayName(SIGDN_FILESYSPATH) }.ok()?;
    let display_name = OwnedPwstr::new(display_name);
    let path = display_name.to_path()?;

    if !has_supported_extension(&path) {
        return None;
    }

    debug_log(&format!("breyta: selected document {}", path.display()));
    Some(SelectedDocument { path })
}

fn is_folder(item: &IShellItem) -> bool {
    // SAFETY: `item` is a live shell interface for the duration of the call.
    match unsafe { item.GetAttributes(SFGAO_FOLDER) } {
        Ok(attributes) => attributes.contains(SFGAO_FOLDER),
        Err(_) => false,
    }
}

/// True when the path ends in `.doc` or `.docx`, ignoring ASCII case.
fn has_supported_extension(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            extension.eq_ignore_ascii_case("doc") || extension.eq_ignore_ascii_case("docx")
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_doc_and_docx_in_any_case() {
        for name in ["a.docx", "a.DOCX", "a.doc", "a.Doc"] {
            assert!(
                has_supported_extension(Path::new(name)),
                "{name} should be supported"
            );
        }
    }

    #[test]
    fn rejects_other_extensions() {
        for name in ["a.pdf", "a.docx.txt", "a", "a.docx ", "a.docm"] {
            assert!(
                !has_supported_extension(Path::new(name)),
                "{name} should be rejected"
            );
        }
    }

    #[test]
    fn accepts_paths_with_dots_and_spaces() {
        assert!(has_supported_extension(Path::new(
            r"C:\Users\me\Quarterly Report (final) v1.2.DOCX"
        )));
    }

    #[test]
    fn trailing_separator_does_not_hide_the_extension() {
        // Path parsing trims trailing separators, so this helper still sees
        // `.docx` for `report.docx/`. Real folders are excluded earlier by the
        // SFGAO_FOLDER check in `single_document`.
        assert!(has_supported_extension(Path::new("report.docx/")));
    }
}
