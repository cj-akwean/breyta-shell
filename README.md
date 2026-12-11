# Breyta Shell

A silent Windows 11 File Explorer command that turns **one** `.doc`/`.docx` file
into a PDF beside the original, using desktop Microsoft Word for pixel-perfect
fidelity.

Right-click a Word document, choose **Convert to PDF**, and the finished PDF
appears in the same folder and is selected for you. No window, no progress bar,
no dialog, no toast.

> **Status:** the DLL, packaging scripts, release bundle, and documentation are
> in place. Behavior that needs real Windows 11 + desktop Word is listed in
> `docs/TESTING.md`.

## What Breyta Shell does

- Adds **Convert to PDF** to the Windows 11 top-level context menu for exactly
  one `.doc` or `.docx` file (any casing).
- Converts that document with the Microsoft Word already installed on your PC.
- Opens the document **read-only**, with macros disabled.
- Writes the PDF next to the source and selects it in Explorer.
- Never overwrites an existing PDF: `report.pdf`, `report 2.pdf`, `report 3.pdf`.

The menu is hidden for folders, multiple selections, and every other extension.
Failures are silent by design.

## What it does not do

- **No internet or network access.** No HTTP client, sockets, or updater.
- **No telemetry, analytics, or crash reporting.**
- **No background service, startup task, or scheduled task.**
- **No changes to your original documents.** They are never written.
- **No private keys in release bundles.** Only the public `.cer` is shipped.
- **No admin rights at runtime.** The COM server runs as you, in `dllhost.exe`.

## Requirements

- Windows 11 build 22000 or later, x64.
- Desktop Microsoft Word (2019, 2021, or Microsoft 365), installed and activated.
- A valid Word license. Breyta Shell itself is free and MIT-licensed.

## Install

### From a release bundle (recommended)

1. Extract the `BreytaShell-Release` folder somewhere you can read.
2. Optional but recommended: check the certificate before running anything.

   ```powershell
   Get-PfxCertificate .\certs\breyta-dev.cer | Format-List Subject, Thumbprint, NotAfter
   ```

   The subject must be `CN=Breyta`; the thumbprint must match the value in
   `README.txt`, and the `.cer` hash must match `SHA256SUMS.txt`.
3. Double-click **`Install-BreytaShell.cmd`**.
4. Accept the single UAC prompt (see below), then use the menu.

The launcher restarts Explorer once so the new menu entry appears immediately.
To install without restarting Explorer, run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

### From the repository

```powershell
# one build, one bundle, one install
.\scripts\build.ps1 -Bundle
.\scripts\install.ps1 -RestartExplorer
```

`build.ps1` creates a development certificate on first use. `install.ps1`
accepts `-MsixPath`, `-AppSource`, `-CerPath`, and `-InstallRoot` when you need
explicit paths.

## Why Windows asks for UAC / certificate trust

Windows 11 only shows top-level File Explorer context-menu extensions for apps
that have an MSIX package identity. The AppX Deployment Service runs as SYSTEM
and validates the package signature against machine certificate stores. A
self-signed package is accepted only when its **public** signing certificate is
in `Local Machine\Trusted People`.

That is the entire reason for the one UAC prompt: `install.ps1` imports exactly
one public certificate (`certs\breyta-dev.cer`, subject `CN=Breyta`) into that
store. It does not install a service, does not create a startup task, and does
not give Breyta Shell administrator rights. The extension still runs with your
normal user token.

If you decline the prompt, the package cannot be trusted and installation fails
with clear instructions. You can also import the certificate manually:
`certlm.msc` → **Trusted People** → **Import** → `breyta-dev.cer`.

## Verify it yourself

- Source code, MIT license: <https://github.com/breyta/breyta-shell>
- `docs/SECURITY-AUDIT.md` — threat model, privacy, 20-point audit.
- `THIRD_PARTY_NOTICES.md` — every linked crate (`windows`, `windows-core` and
  their Microsoft transitive crates only).
- `install.ps1` and `uninstall.ps1` — plain PowerShell, no downloads and no
  encoded payloads; read them in Notepad.
- `SHA256SUMS.txt` in the bundle — compare with
  `Get-FileHash .\Breyta.Shell.msix -Algorithm SHA256`.
- `Get-AuthenticodeSignature .\Breyta.Shell.msix | Format-List *` — inspect the
  signer, thumbprint, and status.
- `Get-PfxCertificate .\certs\breyta-dev.cer` — inspect the certificate before
  trusting it.

Removing everything, including the trusted certificate:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveCertificate -RestartExplorer
```

The script verifies that no package, payload folder, COM registration, app-state
folder, or `CN=Breyta` certificate remains in any of the six stores.

## Uninstall

```powershell
# package + payload + COM key; keeps the signing certificate
.\scripts\uninstall.ps1

# everything, including CurrentUser and LocalMachine certificates (one UAC)
.\scripts\uninstall.ps1 -RemoveCertificate

# also clear the menu entry immediately
.\scripts\uninstall.ps1 -RemoveCertificate -RestartExplorer
```

Documents and PDFs are never touched. If a DLL is still loaded by `dllhost.exe`,
the script retries, renames the payload out of the way, and tells you exactly
what is left; a sign-out or reboot releases the handle. Package removal is per
user: run it in each Windows profile that installed the app.

## Signing

- Default: zero-cost self-signed `CN=Breyta`, created once and reused. It is
  trusted in `CurrentUser\TrustedPeople` and `CurrentUser\Root` so `signtool`
  can verify the chain.
- Custom or CA certificate already imported:

  ```powershell
  .\scripts\build.ps1 -CertificateThumbprint <thumbprint> -Bundle
  ```

- PFX without importing it:

  ```powershell
  .\scripts\build.ps1 -PfxPath C:\keys\breyta.pfx `
    -PfxPassword (Read-Host -AsSecureString) `
    -TimestampUrl http://timestamp.digicert.com -Bundle
  ```

- `-NoTimestamp` disables RFC 3161 timestamping. CA/PFX builds timestamp with
  DigiCert by default; self-signed builds do not need it.
- The certificate subject must equal the manifest publisher exactly. The build
  stops early if they differ.
- CA-signed packages skip the machine trust import; their chain must already
  anchor in a trusted root.
- Public distribution requires a CA-issued code-signing certificate. The
  development certificate is not a substitute.

## Privacy

Breyta Shell collects no data. It has no network code, no telemetry, no crash
reporting, and writes no logs to disk. Document contents never leave your
machine and are only read by the local Word process you already have.

## License

MIT. See `LICENSE`. Provided as-is, without warranty.

---

## Development

```bash
cargo fmt --all --check
cargo clippy --target x86_64-pc-windows-msvc --all-targets -- -D warnings
cargo check  --target x86_64-pc-windows-msvc --all-targets
cargo test
```

```powershell
# build + signed MSIX + release folder
.\scripts\build.ps1 -Bundle

# install from the repo for a smoke test
.\scripts\install.ps1 -RestartExplorer

# package-only, unsigned (inspection)
.\scripts\build.ps1 -SkipSign
```

Full E2E (menu visibility, conversion fidelity, Explorer selection, bundle
install, six-store uninstall) requires Windows 11 with desktop Word. The
complete checklist is in `docs/TESTING.md`.

## Documentation

| File | Contents |
|---|---|
| `docs/TESTING.md` | Automated checks, packaging, bundle, install/uninstall, E2E |
| `docs/SECURITY-AUDIT.md` | Privacy, security, and the 20-point compliance audit |
| `THIRD_PARTY_NOTICES.md` | Dependency licences |
| `full_plan.md` | Phase-by-phase implementation plan and progress log |
