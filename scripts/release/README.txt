BREYTA SHELL @PACKAGE_VERSION@
==============================

WHAT IT DOES
  Adds "Convert to PDF" to the Windows 11 File Explorer right-click menu for a
  single .doc or .docx file. The PDF is written next to the original and
  selected in Explorer. Conversion uses the Microsoft Word already installed on
  this PC: the document is opened read-only, macros are disabled, and existing
  PDFs are never overwritten (report.pdf, report 2.pdf, ...).

WHAT IT DOES NOT DO
  - No internet or network access. None.
  - No telemetry, analytics, or crash reporting.
  - No background service, startup task, or scheduled task.
  - It never edits the original Word document.
  - This bundle contains no private key. certs\breyta-dev.cer is the public
    certificate only.

REQUIREMENTS
  - Windows 11, x64, build 22000 or later.
  - Desktop Microsoft Word (2019, 2021, or Microsoft 365), activated.

INSTALL
  1. Optional but recommended: check the certificate before running anything.
     In PowerShell, in this folder:
       Get-PfxCertificate .\certs\breyta-dev.cer | Format-List Subject, Thumbprint, NotAfter
     Expected subject   : @CERT_SUBJECT@
     Expected thumbprint: @CERT_THUMBPRINT@
     Expected expiry    : @CERT_NOTAFTER@
  2. Double-click Install-BreytaShell.cmd.
  3. Windows asks for administrator approval once. Why:
     Windows 11 shows top-level Explorer menu commands only for packaged apps.
     Windows' AppX installer refuses a self-signed MSIX unless the public
     certificate that signed it is trusted in
     "Local Machine\Trusted People". That one prompt imports this single
     certificate. It does not install a service and does not give Breyta Shell
     administrator rights.
  4. The installer copies the DLL to %LOCALAPPDATA%\Breyta.Shell\app, registers
     the package for your user, and restarts Explorer once.

VERIFY IT YOURSELF
  - Source (MIT): https://github.com/breyta/breyta-shell
  - install.ps1 and uninstall.ps1 in this folder are plain text; open them in
    Notepad and read every line before running them.
  - SECURITY-AUDIT.md explains the threat model and the audit checklist.
  - THIRD_PARTY_NOTICES.txt lists every linked crate.
  - SHA256SUMS.txt lists the SHA-256 of the package, DLL, logo, certificate,
    and scripts. Compare with:
      Get-FileHash .\Breyta.Shell.msix -Algorithm SHA256
  - The package signature can be inspected with:
      Get-AuthenticodeSignature .\Breyta.Shell.msix | Format-List *

USING IT
  Right-click one .doc or .docx file and choose "Convert to PDF". The menu is
  hidden for folders, multiple selections, and other file types. Failures are
  silent by design. If Word is not installed the menu still appears but does
  nothing.

UNINSTALL
  In PowerShell, in this folder:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1
  Remove the trusted certificate as well (one UAC prompt):
    powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveCertificate
  The script verifies that no package, payload folder, COM key, or CN=Breyta
  certificate is left behind. Documents and PDFs are never touched.

TROUBLESHOOTING
  Menu missing:
    Sign out and back in, or run Get-AppxPackage -Name Breyta.Shell.
  Uninstall reports files in use:
    Close Word and Explorer windows, then run uninstall.ps1 -RestartExplorer.
    A reboot releases any remaining dllhost.exe handle.
  Word not found:
    Install desktop Word. The menu is visible but conversions do nothing.

LICENSE
  MIT. See LICENSE.txt. Provided as-is, without warranty.

Build date: @BUILD_DATE@
