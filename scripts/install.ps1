#Requires -Version 5.1
<#
.SYNOPSIS
    Installs Breyta Shell for the current user.

.DESCRIPTION
    Works from the repository (dist\ and certs\) and from a standalone release
    bundle (Breyta.Shell.msix, app\, certs\ next to this script).

    Steps:
      1. Verify Windows 11 x64, the package, and the payload.
      2. If the package is self-signed with the bundled CN=Breyta certificate and
         that certificate is not yet in Local Machine\Trusted People, ask for
         administrator approval once and import it there. CA-signed packages
         skip this because their chain already anchors in a trusted root.
      3. Copy the payload to %LOCALAPPDATA%\Breyta.Shell\app.
      4. Register the sparse MSIX with Add-AppxPackage -ExternalLocation.
      5. Optionally restart Explorer so the menu appears immediately.

    Installation is per-user. The only elevation is the one-time certificate
    trust import, and only for self-signed development certificates.

.PARAMETER MsixPath
    Path to a signed Breyta.Shell.msix. Defaults to the file next to this script
    or dist\Breyta.Shell.msix in the repository.

.PARAMETER AppSource
    Folder holding word2pdf_shell.dll and Assets\. Defaults to app\ next to the
    MSIX, or dist\app in the repository.

.PARAMETER CerPath
    Public signing certificate. Defaults to certs\breyta-dev.cer next to the
    MSIX, or certs\breyta-dev.cer in the repository. Omit-safe: if no
    certificate is present the package is assumed to be CA-signed.

.PARAMETER InstallRoot
    Where the payload is copied. Defaults to
    %LOCALAPPDATA%\Breyta.Shell\app.

.PARAMETER Force
    Continue even when Microsoft Word is not detected.

.PARAMETER RestartExplorer
    Restart Explorer at the end so the new menu entry appears immediately.
#>
[CmdletBinding()]
param(
    [string]$MsixPath = "",
    [string]$AppSource = "",
    [string]$CerPath = "",
    [string]$InstallRoot = "",
    [switch]$Force,
    [switch]$RestartExplorer
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$packageName = "Breyta.Shell"
$clsid = "{48342635-2425-407A-A39E-0D6D13B5FFD8}"

$scriptDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($scriptDir)) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$repoRoot = Split-Path -Parent $scriptDir

if ([string]::IsNullOrEmpty($MsixPath)) {
    $bundleMsix = Join-Path $scriptDir "$packageName.msix"
    $repoMsix = Join-Path $repoRoot "dist\$packageName.msix"
    if (Test-Path -LiteralPath $bundleMsix) {
        $MsixPath = $bundleMsix
    }
    else {
        $MsixPath = $repoMsix
    }
}

if ([string]::IsNullOrEmpty($AppSource)) {
    $candidate = Join-Path (Split-Path -Parent $MsixPath) "app"
    if (Test-Path -LiteralPath $candidate) {
        $AppSource = $candidate
    }
    else {
        $AppSource = Join-Path $repoRoot "dist\app"
    }
}

if ([string]::IsNullOrEmpty($CerPath)) {
    $candidate = Join-Path (Split-Path -Parent $MsixPath) "certs\breyta-dev.cer"
    if (Test-Path -LiteralPath $candidate) {
        $CerPath = $candidate
    }
    elseif (Test-Path -LiteralPath (Join-Path $repoRoot "certs\breyta-dev.cer")) {
        $CerPath = Join-Path $repoRoot "certs\breyta-dev.cer"
    }
}
elseif (-not (Test-Path -LiteralPath $CerPath)) {
    throw "Certificate not found: $CerPath"
}

if ([string]::IsNullOrEmpty($InstallRoot)) {
    $InstallRoot = Join-Path $env:LOCALAPPDATA "$packageName\app"
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Assert-Requirements {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw "Breyta Shell runs on Windows only."
    }
    if (-not [Environment]::Is64BitOperatingSystem) {
        throw "Breyta Shell v1 supports Windows 11 x64 only."
    }

    $build = [Environment]::OSVersion.Version.Build
    if ($build -lt 22000) {
        throw "Windows 11 (build 22000 or later) is required; this machine reports build $build."
    }
}

function Assert-Files {
    if (-not (Test-Path -LiteralPath $MsixPath)) {
        throw ("Package not found: $MsixPath. Run .\scripts\build.ps1, or use a complete " +
               "release bundle that contains $packageName.msix.")
    }
    if (-not (Test-Path -LiteralPath $AppSource)) {
        throw ("Payload folder not found: $AppSource. Run .\scripts\build.ps1, or use a " +
               "release bundle that contains app\word2pdf_shell.dll.")
    }
    $dll = Join-Path $AppSource "word2pdf_shell.dll"
    if (-not (Test-Path -LiteralPath $dll)) {
        throw "Payload not found: $dll. Run .\scripts\build.ps1, or use a complete release bundle."
    }
}

function Test-WordInstalled {
    $progId = Get-ItemProperty -LiteralPath "Registry::HKEY_CLASSES_ROOT\Word.Application" -ErrorAction SilentlyContinue
    return ($null -ne $progId)
}

function Get-BundledCertificate {
    if ([string]::IsNullOrEmpty($CerPath)) {
        return $null
    }
    $resolved = (Resolve-Path -LiteralPath $CerPath).Path
    try {
        return [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($resolved)
    }
    catch {
        throw "Could not read the signing certificate $resolved. Details: $($_.Exception.Message)"
    }
}

function Test-CertificateIsSelfSigned {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)
    $subject = [Convert]::ToBase64String($Certificate.SubjectName.RawData)
    $issuer = [Convert]::ToBase64String($Certificate.IssuerName.RawData)
    return ($subject -eq $issuer)
}

function Test-PackageHasSignature {
    <#
        Structural check for an MSIX signature. Used only when
        Get-AuthenticodeSignature cannot parse the package on this Windows
        build; a signed MSIX always contains AppxSignature.p7x.
    #>
    param([string]$Path)

    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
        try {
            $entry = $zip.Entries | Where-Object { $_.FullName -eq "AppxSignature.p7x" } | Select-Object -First 1
            return ($null -ne $entry)
        }
        finally {
            $zip.Dispose()
        }
    }
    catch {
        return $false
    }
}

function Assert-PackageSignature {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    $resolved = (Resolve-Path -LiteralPath $MsixPath).Path
    $signature = Get-AuthenticodeSignature -FilePath $resolved

    if ($null -eq $signature.SignerCertificate) {
        if (($signature.Status -eq "NotSupportedFileFormat") -or
            ($signature.Status -eq "Incompatible")) {
            if (-not (Test-PackageHasSignature -Path $resolved)) {
                throw ("The package is not signed: $resolved. Use a signed release package, or " +
                       "run .\scripts\build.ps1 without -SkipSign.")
            }
            # Some Windows builds cannot read an MSIX signature with
            # Get-AuthenticodeSignature. Add-AppxPackage still validates it.
            Write-Warning ("This system cannot read the package signature. Continuing; " +
                           "Add-AppxPackage performs the signature check.")
            return $null
        }
        throw ("The package is not signed: $resolved. Use a signed release package, or " +
               "run .\scripts\build.ps1 without -SkipSign.")
    }

    if (($null -ne $Certificate) -and
        ($signature.SignerCertificate.Thumbprint -ne $Certificate.Thumbprint)) {
        throw ("The package signer ($($signature.SignerCertificate.Thumbprint)) does not match " +
               "the bundled certificate ($($Certificate.Thumbprint)). Delete this folder and " +
               "download the release again.")
    }

    if ($signature.Status -ne "Valid") {
        Write-Warning ("Signature status on this machine is '$($signature.Status)'. " +
                       "Add-AppxPackage performs the final trust check.")
    }

    return $signature.SignerCertificate
}

function Test-MachineTrusted {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    $store = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]::TrustedPeople,
        [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
    try {
        $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
        $found = @($store.Certificates | Where-Object { $_.Thumbprint -eq $Certificate.Thumbprint })
        return ($found.Count -gt 0)
    }
    finally {
        $store.Close()
    }
}

function Assert-MachineTrust {
    <#
        Add-AppxPackage is validated by the AppX Deployment Service, which runs as
        SYSTEM and only reads machine stores. Trust in CurrentUser\TrustedPeople
        (what signtool uses) is invisible to it, so a freshly signed self-signed
        package fails with 0x800B0109 until the certificate is trusted for the
        machine. CA-signed packages already chain to a trusted root and need no
        import.
    #>
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    if ($null -eq $Certificate) {
        Write-Host "No bundled certificate; assuming the package chains to a trusted CA."
        return
    }

    if (-not (Test-CertificateIsSelfSigned -Certificate $Certificate)) {
        Write-Host "Package is signed by a CA-issued certificate; no LocalMachine\TrustedPeople import is needed."
        return
    }

    if (Test-MachineTrusted -Certificate $Certificate) {
        return
    }

    $cerFile = (Resolve-Path -LiteralPath $CerPath).Path
    $escapedCer = $cerFile.Replace("'", "''")
    $script = (@'
$ErrorActionPreference = "Stop"
$certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new('__CER__')
$store = [System.Security.Cryptography.X509Certificates.X509Store]::new(
    [System.Security.Cryptography.X509Certificates.StoreName]::TrustedPeople,
    [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
try {
    $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
    $existing = @($store.Certificates | Where-Object { $_.Thumbprint -eq $certificate.Thumbprint })
    if ($existing.Count -eq 0) {
        $store.Add($certificate)
    }
}
finally {
    $store.Close()
}
exit 0
'@).Replace("__CER__", $escapedCer)

    Write-Host "Trusting the signing certificate for this machine (administrator approval needed once)..."
    try {
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($script))
        $process = Start-Process -FilePath "powershell.exe" -Verb RunAs -Wait -PassThru -ArgumentList @(
            "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $encoded
        )
        if ($process.ExitCode -ne 0) {
            throw "The elevated import exited with code $($process.ExitCode)."
        }
    }
    catch {
        throw ("Trusting the certificate needs administrator approval once. Accept the prompt, " +
               "or import $cerFile into 'Local Machine\Trusted People' with certlm.msc, then " +
               "run this script again. Details: " + $_.Exception.Message)
    }

    if (-not (Test-MachineTrusted -Certificate $Certificate)) {
        throw ("The certificate is still not trusted for this machine. Import $cerFile into " +
               "'Local Machine\Trusted People' with certlm.msc, then run this script again.")
    }
}

function Remove-ExistingPackage {
    $existing = @(Get-AppxPackage -Name $packageName -ErrorAction SilentlyContinue)
    foreach ($package in $existing) {
        Write-Host "Removing the previous installation ($($package.PackageFullName))..."
        Remove-AppxPackage -Package $package.PackageFullName -ErrorAction Stop
    }
}

function Copy-Payload {
    param([string]$Source, [string]$Destination)

    if (Test-Path -LiteralPath $Destination) {
        $removed = $false
        $lastError = $null
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                Remove-Item -LiteralPath $Destination -Recurse -Force -ErrorAction Stop
                $removed = $true
                break
            }
            catch {
                $lastError = $_
                if ($attempt -lt 3) {
                    Start-Sleep -Seconds (2 * $attempt)
                }
            }
        }
        if (-not $removed) {
            throw (("Could not replace {0}. dllhost.exe or explorer.exe may still hold the DLL. " +
                    "Run uninstall.ps1 -RestartExplorer (or .\scripts\uninstall.ps1 in the " +
                    "repository), then install again. Details: {1}") -f $Destination, $lastError.Exception.Message)
        }
    }

    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    try {
        Copy-Item -Path (Join-Path $Source "*") -Destination $Destination -Recurse -Force -ErrorAction Stop
    }
    catch {
        throw ("Could not copy the payload to {0}. Details: {1}" -f $Destination, $_.Exception.Message)
    }
}

function Restart-Explorer {
    Write-Host "Restarting Explorer..."
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
        Start-Process explorer.exe
    }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

Assert-Requirements
Assert-Files

$certificate = Get-BundledCertificate
$signer = Assert-PackageSignature -Certificate $certificate
Assert-MachineTrust -Certificate $certificate

if (-not (Test-WordInstalled)) {
    $message = "Microsoft Word (Word.Application) was not found. Conversions will fail until Word is installed."
    if (-not $Force) {
        throw "$message Re-run with -Force to install anyway."
    }
    Write-Warning $message
}

$devRegistrationKey = "HKCU:\Software\Classes\CLSID\$clsid"
if (Test-Path -LiteralPath $devRegistrationKey) {
    Write-Warning ("A per-user COM registration from scripts\dev-register.ps1 exists and can shadow " +
                   "the packaged server. Remove it with: .\scripts\dev-register.ps1 -Unregister")
}

Remove-ExistingPackage

Write-Host "Copying payload to $InstallRoot..."
Copy-Payload -Source $AppSource -Destination $InstallRoot

Write-Host "Registering the package for the current user..."
Add-AppxPackage -Path (Resolve-Path -LiteralPath $MsixPath).Path -ExternalLocation (Resolve-Path -LiteralPath $InstallRoot).Path

$installed = @(Get-AppxPackage -Name $packageName -ErrorAction SilentlyContinue)
if ($installed.Count -eq 0) {
    throw "Package registration failed: $packageName is not installed."
}

$current = $installed | Sort-Object -Property Version -Descending | Select-Object -First 1

Write-Host ""
Write-Host "Installed $packageName version $($current.Version)."
if ($null -ne $signer) {
    Write-Host "Signed by $($signer.Subject) [$($signer.Thumbprint)]."
}
Write-Host "Right-click a .doc or .docx file and choose 'Convert to PDF'."

if ($RestartExplorer) {
    Restart-Explorer
}
else {
    Write-Host "If the menu entry does not appear, restart Explorer or sign out and back in."
}
