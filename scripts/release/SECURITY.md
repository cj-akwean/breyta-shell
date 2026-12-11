# Breyta Shell security notes

Version @PACKAGE_VERSION@, built @BUILD_DATE@.

## What runs

Breyta Shell is a native COM DLL loaded by `dllhost.exe` when Explorer activates
the packaged `IExplorerCommand`. It asks the locally installed Microsoft Word to
export one document to PDF, then asks Explorer to select the result. There is no
executable that runs at logon, no service, and no updater.

## Network and data

- No network or socket code is linked into the DLL.
- No telemetry, analytics, crash reporting, or logging in release builds.
- The only file written is the requested PDF next to the source document.
- The source document is opened read-only and is never modified.
- Existing PDFs are never overwritten.
- Macros are disabled (`msoAutomationSecurityForceDisable`) before opening.

## Why the installer asks for administrator approval

Windows 11 only shows top-level Explorer menu extensions for packages with MSIX
identity. The AppX Deployment Service runs as SYSTEM and validates the package
signature against machine stores. A self-signed package is accepted only when its
public signing certificate is in `Local Machine\Trusted People`.

`install.ps1` therefore imports exactly one certificate:

- Subject: `@CERT_SUBJECT@`
- Thumbprint: `@CERT_THUMBPRINT@`
- Expires: `@CERT_NOTAFTER@`
- File: `certs\breyta-dev.cer` (public key only)

The prompt does not grant administrator rights to the extension. The COM server
still runs as the current user with the current user's token.

This machine-wide trust applies to the certificate, not to a file name: any
package signed with the matching private key would also be trusted. The private
key stays in the builder's `CurrentUser\My` store and is never shipped. Remove
the trust with `uninstall.ps1 -RemoveCertificate`.

## Verify before installing

1. Compare the certificate thumbprint shown in Windows with
   `@CERT_THUMBPRINT@`:

   ```powershell
   Get-PfxCertificate .\certs\breyta-dev.cer | Format-List Subject, Thumbprint, NotAfter
   ```

2. Compare file hashes with `SHA256SUMS.txt`:

   ```powershell
   Get-FileHash .\Breyta.Shell.msix -Algorithm SHA256
   Get-AuthenticodeSignature .\Breyta.Shell.msix | Format-List *
   ```

3. Read `install.ps1` and `uninstall.ps1`. They are plain PowerShell and contain
   no downloads or encoded payloads.
4. Cross-check the MIT source: https://github.com/breyta/breyta-shell
5. Read `SECURITY-AUDIT.md` and `THIRD_PARTY_NOTICES.txt` in this folder.

## What the installer changes

- Copies `app\` to `%LOCALAPPDATA%\Breyta.Shell\app`.
- Imports the public certificate into `Local Machine\Trusted People` once, only
  for a self-signed package, only after administrator approval.
- Registers a sparse MSIX for the current user with
  `Add-AppxPackage -ExternalLocation`.
- Restarts Explorer once when launched through `Install-BreytaShell.cmd`.

It writes no machine-wide registry keys of its own and installs no service.

## What uninstall removes

- Every `Breyta.Shell` package registration for the current user.
- `%LOCALAPPDATA%\Breyta.Shell` and its app-state folder.
- The `HKCU` COM registration written by the optional `dev-register.ps1`.
- With `-RemoveCertificate`: `CN=Breyta` from `CurrentUser` and `LocalMachine`
  `My`, `TrustedPeople`, and `Root`, using `X509Store`, in one elevated pass.

## Residual risks and limitations

- A self-signed development certificate has no revocation and no public audit.
  It is appropriate for local use and testing, not for public distribution.
- The certificate trust is machine-wide for that key. Protect the private key;
  never commit or share a `.pfx`.
- Word is the conversion engine. A malicious document is exposed to Word's own
  attack surface; macros are disabled, but Word parsing bugs remain Word's risk.
- Conversion failures are silent by design, so a failure can look like nothing
  happened.
- Windows 11 x64 only.
- A loaded DLL cannot be deleted until `dllhost.exe` unloads it; a reboot or
  sign-out may be required if uninstall reports a locked payload.

## Reporting

Open an issue at https://github.com/breyta/breyta-shell/issues with the version,
Windows build, and the output of the verification commands above. Do not attach
documents or private keys.
