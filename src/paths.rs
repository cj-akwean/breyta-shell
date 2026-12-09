//! Collision-safe output naming.
//!
//! The PDF is written next to the source document and an existing file is never
//! overwritten. Instead the name is incremented the way macOS Finder does:
//! `report.pdf`, `report 2.pdf`, `report 3.pdf`.
//!
//! The name is claimed by creating an empty file with `create_new`, which is
//! atomic on both NTFS and network shares. Word then overwrites that placeholder.
//! If the conversion fails before the placeholder is filled, the [`Drop`]
//! implementation removes it again.

use std::ffi::{OsStr, OsString};
use std::fmt;
use std::fs::{self, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};

/// Upper bound on collision suffixes. Reaching it means the directory is
/// unusable, not that the user needs a 10 001st PDF.
const MAX_ATTEMPTS: u32 = 10_000;

/// A claimed output path that is removed again unless it is committed.
///
/// Call [`ReservedOutput::commit`] once the file at [`ReservedOutput::path`] is
/// the finished PDF. Dropping an uncommitted reservation deletes the empty
/// placeholder, so a failed or panicking conversion leaves no clutter.
#[derive(Debug)]
pub struct ReservedOutput {
    path: PathBuf,
    committed: bool,
}

impl ReservedOutput {
    /// The path that was reserved for the output PDF.
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Keeps the file at [`Self::path`] when this value is dropped.
    pub fn commit(&mut self) {
        self.committed = true;
    }
}

impl Drop for ReservedOutput {
    fn drop(&mut self) {
        if !self.committed {
            // Best effort: the placeholder is empty, so a failure here is harmless.
            let _ = fs::remove_file(&self.path);
        }
    }
}

/// Claims the first free `<stem>.pdf`, `<stem> 2.pdf`, `<stem> 3.pdf`, ... next
/// to `source`.
///
/// The returned reservation owns an empty placeholder file. Convert into it and
/// then call [`ReservedOutput::commit`].
///
/// # Errors
///
/// Returns [`PathError::InvalidSource`] when `source` has no file name, and
/// [`PathError::Io`] when the directory cannot be written or a candidate fails
/// for a reason other than a name collision.
pub fn reserve_output(source: &Path) -> Result<ReservedOutput, PathError> {
    let stem = source
        .file_stem()
        .ok_or_else(|| PathError::InvalidSource(source.to_path_buf()))?;
    let directory = source.parent().unwrap_or_else(|| Path::new(""));

    for attempt in 1..=MAX_ATTEMPTS {
        let candidate = directory.join(candidate_name(stem, attempt));

        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(_placeholder) => {
                return Ok(ReservedOutput {
                    path: candidate,
                    committed: false,
                });
            }
            Err(error) if is_name_taken(&error, &candidate) => continue,
            Err(source_error) => {
                return Err(PathError::Io {
                    path: candidate,
                    source: source_error,
                });
            }
        }
    }

    Err(PathError::Exhausted {
        directory: directory.to_path_buf(),
    })
}

/// Builds `stem.pdf` for the first attempt and `stem N.pdf` afterwards.
fn candidate_name(stem: &OsStr, attempt: u32) -> OsString {
    let mut name = OsString::from(stem);
    if attempt > 1 {
        name.push(" ");
        name.push(attempt.to_string());
    }
    name.push(".pdf");
    name
}

/// True when the failed `create_new` means "this name is already used".
///
/// Windows reports an existing directory as `PermissionDenied` in some cases,
/// so both kinds count as a collision when the path exists.
fn is_name_taken(error: &io::Error, candidate: &Path) -> bool {
    match error.kind() {
        io::ErrorKind::AlreadyExists => true,
        io::ErrorKind::PermissionDenied => candidate.is_dir(),
        _ => false,
    }
}

/// Why an output path could not be reserved.
#[derive(Debug)]
pub enum PathError {
    /// The source path has no file name to build an output name from.
    InvalidSource(PathBuf),
    /// The directory or a candidate path could not be used.
    Io {
        /// Path that failed.
        path: PathBuf,
        /// Underlying filesystem error.
        source: io::Error,
    },
    /// Every candidate up to [`MAX_ATTEMPTS`] was already taken.
    Exhausted {
        /// Directory that ran out of free names.
        directory: PathBuf,
    },
}

impl fmt::Display for PathError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidSource(path) => {
                write!(
                    formatter,
                    "source path has no file name: {}",
                    path.display()
                )
            }
            Self::Io { path, source } => {
                write!(formatter, "cannot create {}: {source}", path.display())
            }
            Self::Exhausted { directory } => {
                write!(formatter, "no free pdf name in {}", directory.display())
            }
        }
    }
}

impl std::error::Error for PathError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io { source, .. } => Some(source),
            Self::InvalidSource(_) | Self::Exhausted { .. } => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_candidate_uses_the_source_stem() {
        assert_eq!(
            candidate_name(OsStr::new("report"), 1),
            OsString::from("report.pdf")
        );
    }

    #[test]
    fn later_candidates_get_a_counter() {
        assert_eq!(
            candidate_name(OsStr::new("report"), 2),
            OsString::from("report 2.pdf")
        );
        assert_eq!(
            candidate_name(OsStr::new("report"), 10),
            OsString::from("report 10.pdf")
        );
    }

    #[test]
    fn candidate_name_keeps_unicode_and_spaces() {
        assert_eq!(
            candidate_name(OsStr::new("Résumé (final)"), 3),
            OsString::from("Résumé (final) 3.pdf")
        );
    }
}
