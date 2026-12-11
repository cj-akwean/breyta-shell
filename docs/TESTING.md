# Testing Breyta Shell

Two environments matter:

- **Any OS with Rust** can format, lint, and type-check the Windows target.
- **Windows 11 x64 with desktop Word** is required to run tests, package, and
  validate behaviour. Nothing below can be replaced by a build on Linux.

## 1. Automated checks

Run these before every commit:

```bash
cargo fmt --all --check
cargo clippy --target x86_64-pc-windows-msvc --all-targets -- -D warnings
cargo check  --target x86_64-pc-windows-msvc --all-targets
```

On Windows, also run the tests and inspect the DLL exports:

```powershell
cargo test
cargo build --release --target x86_64-pc-windows-msvc

$dumpbin = Get-ChildItem "$env:VCToolsInstallDir\bin\Hostx64\x64\dumpbin.exe"
& $dumpbin.FullName /exports target\x86_64-pc-windows-msvc\release\word2pdf_shell.dll
```

Expected exports: `DllGetClassObject` and `DllCanUnloadNow`.

### What the tests cover

| Test file | Covers |
|---|---|
| `src/paths.rs` | Output name construction: first name, counters, Unicode, spaces |
| `src/selection.rs` | `.doc`/`.docx` filtering, case-insensitivity, path edge cases |
| `tests/paths.rs` | Real filesystem: collisions, existing directories, drop/commit cleanup, Windows case-insensitive collision |

## 2. Packaging smoke test (do this first)

This is the highest-risk part: package identity, the surrogate server, and the
external DLL path must all line up.

```powershell
.\scripts\build.ps1
.\scripts\install.ps1 -RestartExplorer
```

`install.ps1` asks for administrator approval once, to trust the development
signing certificate in `LocalMachine\TrustedPeople` (self-signed builds only; a
CA-signed package skips the prompt). Without that the AppX Deployment Service
rejects the package with `0x800B0109`, because it runs as SYSTEM and cannot see
per-user certificate stores. If the prompt is declined, import
`certs\breyta-dev.cer` into `Local Machine → Trusted People` with `certlm.msc`
and re-run the script.

Check the menu matrix on a folder with test files:

| Selection | Expected |
|---|---|
| One `report.docx` | **Convert to PDF** visible in the top-level menu (not under "Show more options") |
| One `REPORT.DOCX` | Visible |
| One `legacy.doc` | Visible |
| One `notes.txt` | Not visible |
| One `report.pdf` | Not visible |
| One folder | Not visible |
| Two `.docx` files | Not visible |
| Mixed `.docx` + `.txt` | Not visible |
| Empty area / background | Not visible |

If the entry never appears:

1. `Get-AppxPackage -Name Breyta.Shell` — is the package registered?
2. `Get-AppxPackage -Name Breyta.Shell | Select InstallLocation` — does the
   folder contain `word2pdf_shell.dll`?
3. Restart Explorer, then sign out and back in.
4. Check `Event Viewer → Applications and Services Logs → Microsoft → Windows →
   AppXDeployment-Server` for manifest errors.

### Release bundle

```powershell
.\scripts\build.ps1 -Bundle
```

Expected in `BreytaShell-Release\`:

- `Breyta.Shell.msix`, `app\word2pdf_shell.dll`, `app\Assets\Logo.png`
- `certs\breyta-dev.cer` (public only)
- `install.ps1`, `uninstall.ps1`, `Install-BreytaShell.cmd`
- `README.txt`, `SECURITY.md`, `SECURITY-AUDIT.md`, `LICENSE.txt`,
  `THIRD_PARTY_NOTICES.txt`, `SHA256SUMS.txt`

Checks:

- `Get-ChildItem -Recurse -Include *.pfx,*.pvk,*.key,*.pem` returns nothing.
- `Get-FileHash` for the MSIX matches the first line of `SHA256SUMS.txt`.
- Copy the folder outside the repo and run `Install-BreytaShell.cmd`; the menu
  works after the one Explorer restart.
- `README.txt` thumbprint equals
  `(Get-PfxCertificate .\certs\breyta-dev.cer).Thumbprint`.

### Signing matrix

| Build | Expected |
|---|---|
| `build.ps1` (no parameters) | self-signed `CN=Breyta`, no timestamp, bundle installs |
| `-CertificateThumbprint <thumb>` | signs with that cert; no machine trust prompt on install |
| `-PfxPath ... -PfxPassword ...` | signs from PFX; PFX never appears in `dist\` or the bundle |
| `-TimestampUrl <url>` | `signtool` uses `/tr`; signature carries a timestamp |
| `-NoTimestamp` | no timestamp |
| certificate subject != `CN=Breyta` | fails before MakeAppx with a publisher message |
| `-Bundle -SkipSign` | fails |

## 3. Conversion matrix

Prepare a test folder with these documents:

- `simple.docx` — a paragraph of text.
- `complex.docx` — tables, merged cells, custom fonts, headers/footers, images,
  section breaks, footnotes, and a table of contents.
- `large.docx` — 100+ pages.
- `legacy.doc` — saved as Word 97-2003.
- `unicode name (final) v1.2.docx`.
- `open-in-word.docx` — open it in Word, make an unsaved edit, keep it open.

For each file: right-click → **Convert to PDF**.

| Case | Expected |
|---|---|
| `simple.docx` | PDF appears beside the source, opens with correct text |
| `complex.docx` | Layout, fonts, headers, images, and pagination match Word |
| `large.docx` | Completes without timeout; page count matches |
| `legacy.doc` | Converts from the old format |
| `unicode name (final) v1.2.docx` | `unicode name (final) v1.2.pdf` is created |
| `open-in-word.docx` with unsaved edits | PDF reflects the last saved state; the user's Word window stays open with their edits |
| Word not running beforehand | No `WINWORD.EXE` remains afterwards (Task Manager) |

### Failure cases (must be silent)

| Case | Expected |
|---|---|
| `corrupt.docx` (truncate a copy) | Nothing visible happens; no PDF; no orphan Word |
| Password-protected `.docx` | Nothing visible happens; no PDF; no orphan Word |
| Macro-enabled document renamed to `.docx` | Macros never run; file converts or fails silently |
| File downloaded from the internet (Mark-of-the-Web) | Either converts or fails silently; no dialog |
| Read-only output folder | Nothing visible happens; no partial PDF |
| Word not installed (optional VM) | Menu still appears; clicking does nothing |

After each failure case, confirm in Task Manager that no `WINWORD.EXE` is left
behind, and that no `*.pdf` placeholder of size zero remains.

## 4. Naming

| Setup | Expected output |
|---|---|
| `report.docx`, no PDFs | `report.pdf` |
| `report.pdf` already exists | `report 2.pdf` |
| `report.pdf` and `report 2.pdf` exist | `report 3.pdf` |
| `report 2.pdf` exists but `report.pdf` does not | `report.pdf` |
| `REPORT.PDF` exists (Windows) | `report 2.pdf` |
| Existing PDF with content | Never overwritten; content unchanged |

## 5. Explorer selection

After a successful conversion:

- The new PDF is selected in the Explorer window that was already open.
- If no window was open on that folder, one opens and the PDF is selected.
- Explorer does not steal focus until the file is ready.
- The mouse cursor does not show a wait spinner for the whole conversion.

## 6. UX

- Dark mode, light mode, and a high-contrast theme: the icon and text render
  correctly and the icon adapts to the theme.
- 100 % and 200 % display scaling: icon is crisp, menu text is not clipped.
- Keyboard: select a `.docx`, press `Shift+F10` or the Menu key, navigate to
  **Convert to PDF** with the arrow keys, press Enter. Conversion runs.
- The label reads exactly `Convert to PDF`.

## 7. Install, upgrade, uninstall

| Step | Expected |
|---|---|
| `install.ps1` on a fresh profile | Succeeds with exactly one UAC prompt (self-signed); CA-signed builds need none |
| `install.ps1` again (same version) | Reinstalls cleanly; no duplicate menu entries |
| `build.ps1` after bumping the version, then `install.ps1` | Upgrade succeeds; menu still works |
| `uninstall.ps1` | Package removed; menu entry gone after Explorer restart |
| `uninstall.ps1 -RemoveCertificate` | `CN=Breyta` removed from `CurrentUser\My`, `TrustedPeople`, `Root` and `LocalMachine\My`, `TrustedPeople`, `Root` (one admin prompt) |
| `install.ps1` from the repo | Uses `dist\app`, `dist\Breyta.Shell.msix`, `certs\` |
| `install.ps1` from a bundle | Uses `app\`, `Breyta.Shell.msix`, `certs\` next to the script |
| stale `certs\breyta-dev.cer` | Installer refuses with a thumbprint mismatch |
| CA-signed package without `breyta-dev.cer` | Installer skips trust import; chain must be trusted |
| UAC declined during uninstall | Non-zero exit; verification lists remaining thumbprints and `certlm.msc` steps |
| `uninstall.ps1` with a locked DLL | Retries, quarantines, reports the exact leftover |
| `uninstall.ps1 -RestartExplorer` | Releases dllhost, deletes payload, menu gone |
| After any uninstall | `Get-AppxPackage` empty, `%LOCALAPPDATA%\Breyta.Shell` absent, HKCU CLSID absent |
| After uninstall | Existing PDFs and Word documents untouched |

## 8. Uninstall verification

```powershell
.\scripts\uninstall.ps1 -RemoveCertificate -RestartExplorer

Get-AppxPackage -Name Breyta.Shell
Test-Path "$env:LOCALAPPDATA\Breyta.Shell"
Test-Path "HKCU:\Software\Classes\CLSID\{48342635-2425-407A-A39E-0D6D13B5FFD8}"
Get-ChildItem Cert:\CurrentUser\My, Cert:\CurrentUser\TrustedPeople,
  Cert:\CurrentUser\Root, Cert:\LocalMachine\My,
  Cert:\LocalMachine\TrustedPeople, Cert:\LocalMachine\Root |
  Where-Object { $_.Subject -eq 'CN=Breyta' }
```

Every command must return nothing. Run the uninstall twice: the second run must
succeed without a UAC prompt (no machine certificates left).

## 9. Concurrency

Select one `.docx` and trigger the command repeatedly (open the menu, invoke,
repeat quickly). Expectations:

- Every invocation produces a unique `report N.pdf`.
- No crash, no orphan `WINWORD.EXE`, no partially written PDF.
- The DLL is never unloaded mid-conversion (no silent failures under load).

## 10. Sign-off

| Area | Owner | Date | Result |
|---|---|---|---|
| Automated checks | | | |
| Packaging smoke | | | |
| Conversion matrix | | | |
| Failure/silence matrix | | | |
| Naming | | | |
| Explorer selection | | | |
| UX and accessibility | | | |
| Install/uninstall | | | |
| Release bundle | | | |
| Uninstall verification | | | |
| Concurrency | | | |

A release requires every row signed off on real Windows 11 hardware with
desktop Word installed.
