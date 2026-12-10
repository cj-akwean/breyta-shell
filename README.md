# Breyta Shell

A silent Windows 11 File Explorer command that turns **one** `.doc`/`.docx` file
into a PDF beside the original, using desktop Microsoft Word for pixel-perfect
fidelity.

Right-click a Word document in Explorer, choose **Convert to PDF**, and the
finished PDF appears in the same folder and is selected for you. No window, no
progress bar, no dialog, no toast.

> **Status: feature-complete, pending Windows validation.** The DLL, the
> packaging scripts, and the documentation are in place. Everything that needs
> Windows 11 with desktop Word (tests, packaging, E2E) is listed in
> `docs/TESTING.md` and has not been run yet. See `full_plan.md` for the phase
> history.

## Requirements

- Windows 11 build 22000 or later, x64.
- Desktop Microsoft Word (2019, 2021, or Microsoft 365) installed and activated.
  Word is the conversion engine; this tool does not bundle one.
- A valid Microsoft Word license. Breyta Shell itself is free.

## Behaviour

| Selection | Menu entry |
|---|---|
| Exactly one `.doc` / `.docx` file (any casing) | **Convert to PDF** |
| Anything else: folders, multiple files, other extensions | Hidden |

- Output is written next to the source file. Existing files are never
  overwritten: `report.pdf`, then `report 2.pdf`, then `report 3.pdf`.
- The source is opened read-only, so a document that is open in Word is
  converted from its last-saved state and your open copy is left alone.
- Failures are silent by design: if Word is missing, the file is corrupt, or the
  folder is read-only, nothing happens and nothing is shown.

## Install and uninstall

```powershell
# from a normal PowerShell in the repo root; one UAC prompt the first time
.\scripts\install.ps1

# remove everything again
.\scripts\uninstall.ps1
```

Installation is per-user: no machine-wide registry keys, and nothing runs as
administrator. The only elevation is a single approval when `install.ps1` adds
the development certificate to the machine trust store — the AppX Deployment
Service runs as SYSTEM and cannot see per-user trust. See `docs/TESTING.md` for
the manual verification checklist.

### Development signing

Development builds are signed with a self-signed certificate. It lives in your
`CurrentUser` stores (`My` for the private key, `Root` so `signtool` can build a
chain) and is trusted machine-wide in `LocalMachine\TrustedPeople` so packages
install. It is **not** a substitute for a real code-signing certificate; public
distribution requires one from a trusted CA.

## Privacy

Breyta Shell collects no data. It has no network code, no telemetry, no crash
reporting, and writes no logs to disk. Document contents never leave your
machine and are only read by the local Word process you already have.

## License

MIT. See `LICENSE`. Provided as-is, without warranty.

---

## Development

```bash
# format and lint (any OS)
cargo fmt --check
cargo clippy --target x86_64-pc-windows-msvc --all-targets -- -D warnings

# type-check for Windows from Linux/macOS
cargo check --target x86_64-pc-windows-msvc

# tests and packaging need Windows
cargo test
.\scripts\build.ps1
```

Full E2E (menu visibility, conversion fidelity, Explorer selection) requires a
Windows 11 machine with desktop Word. The complete checklist is in
`docs/TESTING.md`.

## Documentation

| File | Contents |
|---|---|
| `docs/TESTING.md` | Automated checks and the manual E2E checklist |
| `docs/SECURITY-AUDIT.md` | Privacy, security, and the 20-point compliance audit |
| `THIRD_PARTY_NOTICES.md` | Dependency licences |
| `full_plan.md` | Phase-by-phase implementation plan and progress log |
