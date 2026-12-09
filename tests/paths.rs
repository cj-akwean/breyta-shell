//! Filesystem behaviour of the collision-safe output resolver.
//!
//! These tests touch the real filesystem through a small RAII temporary
//! directory, because the interesting part of the resolver is the atomic
//! `create_new` claim rather than string formatting.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use word2pdf_shell::paths::{reserve_output, PathError};

/// Temporary directory that deletes itself, even when a test fails.
struct TempDir(PathBuf);

impl TempDir {
    fn new(label: &str) -> Self {
        static COUNTER: AtomicU32 = AtomicU32::new(0);
        let unique = format!(
            "breyta-paths-{label}-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::Relaxed)
        );
        let path = std::env::temp_dir().join(unique);
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    fn path(&self) -> &Path {
        &self.0
    }

    fn touch(&self, name: &str) -> PathBuf {
        let path = self.0.join(name);
        fs::write(&path, b"existing").unwrap();
        path
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn first_conversion_uses_the_source_name() {
    let dir = TempDir::new("first");
    let source = dir.touch("report.docx");

    let reserved = reserve_output(&source).unwrap();

    assert_eq!(reserved.path(), dir.path().join("report.pdf"));
    assert!(reserved.path().exists(), "the reservation creates the file");
}

#[test]
fn collisions_increment_until_a_free_name_is_found() {
    let dir = TempDir::new("collisions");
    let source = dir.touch("report.docx");
    dir.touch("report.pdf");
    dir.touch("report 2.pdf");

    let reserved = reserve_output(&source).unwrap();

    assert_eq!(reserved.path(), dir.path().join("report 3.pdf"));
}

#[test]
fn an_existing_counter_without_the_base_name_is_skipped() {
    let dir = TempDir::new("gap");
    let source = dir.touch("report.docx");
    dir.touch("report 2.pdf");

    let reserved = reserve_output(&source).unwrap();

    assert_eq!(reserved.path(), dir.path().join("report.pdf"));
}

#[test]
fn names_with_spaces_dots_parentheses_and_unicode_are_preserved() {
    let dir = TempDir::new("names");
    let source = dir.touch("Résumé (final) v1.2.docx");

    let reserved = reserve_output(&source).unwrap();

    assert_eq!(reserved.path(), dir.path().join("Résumé (final) v1.2.pdf"));
}

#[test]
fn a_legacy_doc_file_drops_its_extension() {
    let dir = TempDir::new("legacy");
    let source = dir.touch("contract.doc");

    let reserved = reserve_output(&source).unwrap();

    assert_eq!(reserved.path(), dir.path().join("contract.pdf"));
}

#[test]
fn dropping_an_uncommitted_reservation_removes_the_placeholder() {
    let dir = TempDir::new("drop");
    let source = dir.touch("report.docx");

    let path = {
        let reserved = reserve_output(&source).unwrap();
        reserved.path().to_path_buf()
    };

    assert!(!path.exists(), "an abandoned reservation must not linger");
}

#[test]
fn committing_keeps_the_file() {
    let dir = TempDir::new("commit");
    let source = dir.touch("report.docx");

    let path = {
        let mut reserved = reserve_output(&source).unwrap();
        reserved.commit();
        reserved.path().to_path_buf()
    };

    assert!(path.exists(), "a committed reservation must survive");
}

#[test]
fn an_existing_directory_counts_as_a_collision() {
    let dir = TempDir::new("directory");
    let source = dir.touch("report.docx");
    fs::create_dir(dir.path().join("report.pdf")).unwrap();

    let reserved = reserve_output(&source).unwrap();

    assert_eq!(reserved.path(), dir.path().join("report 2.pdf"));
}

#[test]
fn a_source_without_a_file_name_is_rejected() {
    let error = reserve_output(Path::new("")).unwrap_err();

    assert!(matches!(error, PathError::InvalidSource(_)), "got {error}");
}

#[cfg(windows)]
#[test]
fn windows_case_insensitive_collision_is_respected() {
    let dir = TempDir::new("case");
    let source = dir.touch("report.docx");
    dir.touch("REPORT.PDF");

    let reserved = reserve_output(&source).unwrap();

    assert_eq!(reserved.path(), dir.path().join("report 2.pdf"));
}
