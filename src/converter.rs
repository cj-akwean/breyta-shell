//! Headless conversion through desktop Microsoft Word.
//!
//! Word is driven through COM automation so complex tables, embedded fonts,
//! headers, and pagination match what the user sees in Word. Everything is
//! wrapped in RAII guards: a failure at any step closes the document, quits
//! Word, and releases COM, so no `WINWORD.EXE` is left behind.
//!
//! Nothing here shows UI: Word runs invisible with alerts and macros disabled.

use std::fmt;
use std::path::Path;

use windows_core::Error;

use crate::com::{ComApartment, Dispatch, Variant};
use crate::paths::reserve_output;
use crate::util::debug_log;

/// `wdAlertsNone`: never prompt, even for "file is read-only" or "overwrite?".
const WD_ALERTS_NONE: i32 = 0;
/// `wdDoNotSaveChanges`: closing and quitting never saves the user's document.
const WD_DO_NOT_SAVE_CHANGES: i32 = 0;
/// `wdExportFormatPDF`.
const WD_EXPORT_FORMAT_PDF: i32 = 17;
/// `msoAutomationSecurityForceDisable`: macros in opened documents never run.
const MSO_AUTOMATION_SECURITY_FORCE_DISABLE: i32 = 3;

/// Converts `source` into `output` and leaves nothing running on failure.
///
/// The caller must have initialized a COM apartment on this thread (see
/// [`run`]).
///
/// # Errors
///
/// Returns [`ConvertError`] when Word cannot be started, the document cannot be
/// opened or exported, or the exported file is missing or empty.
fn convert(source: &Path, output: &Path) -> Result<(), ConvertError> {
    let session = WordSession::start()?;
    let document = session.open(source)?;

    document.export_pdf(output)?;

    // Explicit drop order documents the contract: document, then Word, then COM.
    drop(document);
    drop(session);

    verify_output(output)
}

/// Converts one document chosen in Explorer, reserving a free output name.
///
/// This is the whole worker body: it never returns an error to Explorer and
/// never shows anything to the user. Failures are silent by design.
pub(crate) fn run(source: &Path) {
    // One apartment for the whole job: conversion and the Explorer selection
    // both use COM, and the selection must not run after COM is torn down.
    let Ok(_apartment) = ComApartment::initialize() else {
        debug_log("breyta: com could not be initialized");
        return;
    };

    let Ok(mut reservation) = reserve_output(source) else {
        debug_log("breyta: no free output name");
        return;
    };

    match convert(source, reservation.path()) {
        Ok(()) => {
            reservation.commit();
            debug_log(&format!("breyta: wrote {}", reservation.path().display()));
            crate::shell_select::select_in_explorer(reservation.path());
        }
        Err(error) => {
            // The reservation drops here, removing the empty placeholder.
            debug_log(&format!("breyta: conversion failed: {error}"));
        }
    }
}

fn verify_output(output: &Path) -> Result<(), ConvertError> {
    match std::fs::metadata(output) {
        Ok(metadata) if metadata.len() > 0 => Ok(()),
        Ok(_) => Err(ConvertError::EmptyOutput),
        Err(source) => Err(ConvertError::Io {
            path: output.to_path_buf(),
            source,
        }),
    }
}

/// A running `Word.Application` instance owned by this thread.
struct WordSession {
    application: Dispatch,
}

impl WordSession {
    fn start() -> Result<Self, ConvertError> {
        let application =
            Dispatch::create("Word.Application").map_err(|_| ConvertError::WordUnavailable)?;

        // Own the session first so a failed property set still quits Word.
        let session = Self { application };

        // Configure before opening anything: invisible, no prompts, no macros.
        session
            .application
            .put("Visible", Variant::from_bool(false))?;
        session
            .application
            .put("DisplayAlerts", Variant::from_i32(WD_ALERTS_NONE))?;
        session.application.put(
            "AutomationSecurity",
            Variant::from_i32(MSO_AUTOMATION_SECURITY_FORCE_DISABLE),
        )?;
        session
            .application
            .put("ScreenUpdating", Variant::from_bool(false))?;

        Ok(session)
    }

    fn open(&self, source: &Path) -> Result<WordDocument, ConvertError> {
        let documents = Dispatch::from_dispatch(
            self.application
                .get("Documents")?
                .as_dispatch()
                .ok_or(ConvertError::UnexpectedType)?,
        );

        // Documents.Open(FileName, ConfirmConversions, ReadOnly, AddToRecentFiles).
        // Read-only keeps a document that is already open in Word convertible
        // from its last saved state without a lock conflict.
        let document = documents.call(
            "Open",
            vec![
                Variant::from_os_str(source.as_os_str()),
                Variant::from_bool(false),
                Variant::from_bool(true),
                Variant::from_bool(false),
            ],
        )?;

        Ok(WordDocument {
            document: Dispatch::from_dispatch(
                document.as_dispatch().ok_or(ConvertError::UnexpectedType)?,
            ),
        })
    }
}

impl Drop for WordSession {
    fn drop(&mut self) {
        // Best effort: if quitting fails the OS still tears the server down.
        let _ = self
            .application
            .call("Quit", vec![Variant::from_i32(WD_DO_NOT_SAVE_CHANGES)]);
    }
}

/// An open Word document that closes itself without saving.
struct WordDocument {
    document: Dispatch,
}

impl WordDocument {
    fn export_pdf(&self, output: &Path) -> Result<(), ConvertError> {
        // ExportAsFixedFormat(OutputFileName, ExportFormat, OpenAfterExport).
        self.document.call(
            "ExportAsFixedFormat",
            vec![
                Variant::from_os_str(output.as_os_str()),
                Variant::from_i32(WD_EXPORT_FORMAT_PDF),
                Variant::from_bool(false),
            ],
        )?;

        Ok(())
    }
}

impl Drop for WordDocument {
    fn drop(&mut self) {
        let _ = self
            .document
            .call("Close", vec![Variant::from_i32(WD_DO_NOT_SAVE_CHANGES)]);
    }
}

/// Why a conversion did not produce a PDF.
#[derive(Debug)]
pub(crate) enum ConvertError {
    /// COM could not be initialized or a call was rejected.
    Com(Error),
    /// `Word.Application` is not registered, or Word refused to start.
    WordUnavailable,
    /// A COM call returned an unexpected variant type.
    UnexpectedType,
    /// Word reported success but the PDF is empty.
    EmptyOutput,
    /// The output file could not be inspected after conversion.
    Io {
        /// Path that failed.
        path: std::path::PathBuf,
        /// Underlying filesystem error.
        source: std::io::Error,
    },
}

impl From<Error> for ConvertError {
    fn from(error: Error) -> Self {
        Self::Com(error)
    }
}

impl fmt::Display for ConvertError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Com(error) => write!(formatter, "word automation failed: {error}"),
            Self::WordUnavailable => write!(formatter, "word is not available"),
            Self::UnexpectedType => write!(formatter, "word returned an unexpected value"),
            Self::EmptyOutput => write!(formatter, "word produced an empty pdf"),
            Self::Io { path, source } => {
                write!(formatter, "cannot read {}: {source}", path.display())
            }
        }
    }
}

impl std::error::Error for ConvertError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Com(error) => Some(error),
            Self::Io { source, .. } => Some(source),
            Self::WordUnavailable | Self::UnexpectedType | Self::EmptyOutput => None,
        }
    }
}
