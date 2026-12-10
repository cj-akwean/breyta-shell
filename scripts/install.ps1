#Requires -Version 5.1
<#
.SYNOPSIS
    Installs Breyta Shell for the current user.

.DESCRIPTION
    Copies the external payload to %LOCALAPPDATA%\Breyta.Shell\app, registers the
    sparse MSIX with that folder as the external location, and verifies the
    result. Re-running the script upgrades an existing installation.

    Installation itself is per-user. The one exception is trust for the
    development signing certificate: the AppX Deployment Service runs as SYSTEM
    and only reads machine stores, so the certificate is imported into
    'Local Machine\Trusted People' with a single administrator prompt. That
    prompt never appears again unless the certificate is recreated.

.PARAMETER MsixPath
    Path to a signed Breyta.Shell.msix. Defaults to dist\Breyta.Shell.msix.

.PARAMETER AppSource
    Folder holding word2pdf_shell.dll and Assets\. Defaults to dist\app.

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
    [string]$InstallRoot = "",
    [switch]$Force,
    [switch]$RestartExplorer
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$root = Split-Path -Parent $PSScriptRoot
$packageName = "Breyta.Shell"
$cerPath = Join-Path $root "certs\breyta-dev.cer"

if ([string]::IsNullOrEmpty($MsixPath)) { $MsixPath = Join-Path $root "dist\Breyta.Shell.msix" }
if ([string]::IsNullOrEmpty($AppSource)) { $AppSource = Join-Path $root "dist\app" }
if ([string]::IsNullOrEmpty($InstallRoot)) {
    $InstallRoot = Join-Path $env:LOCALAPPDATA "Breyta.Shell\app"
}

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

function Test-WordInstalled {
    $progId = Get-ItemProperty -LiteralPath "Registry::HKEY_CLASSES_ROOT\Word.Application" -ErrorAction SilentlyContinue
    return ($null -ne $progId)
}

function Assert-Files {
    if (-not (Test-Path -LiteralPath $MsixPath)) {
        throw "Package not found: $MsixPath. Run .\scripts\build.ps1 first."
    }
    $dll = Join-Path $AppSource "word2pdf_shell.dll"
    if (-not (Test-Path -LiteralPath $dll)) {
        throw "Payload not found: $dll. Run .\scripts\build.ps1 first."
    }
}

function Get-SigningCertificate {
    <#
        The build writes the certificate it signed with to certs\breyta-dev.cer.
        Reading that file avoids guessing which CN=Breyta certificate is current.
    #>
    if (-not (Test-Path -LiteralPath $CerPath)) {
        throw "Signing certificate not found: $CerPath. Run .\scripts\build.ps1 first."
    }
    return [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
        (Resolve-Path -LiteralPath $CerPath).Path)
}

function Test-MachineTrusted {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    $trusted = Get-ChildItem "Cert:\LocalMachine\TrustedPeople" -ErrorAction SilentlyContinue |
        Where-Object { $_.Thumbprint -eq $Certificate.Thumbprint } |
        Select-Object -First 1
    return ($null -ne $trusted)
}

function Assert-MachineTrust {
    <#
        Add-AppxPackage is validated by the AppX Deployment Service, which runs as
        SYSTEM and therefore only reads machine stores. Trust in
        CurrentUser\TrustedPeople (what signtool uses) is invisible to it, so a
        freshly signed development package fails with 0x800B0109 until the
        certificate is trusted for the machine. That import needs administrator
        approval exactly once.
    #>
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    if (Test-MachineTrusted -Certificate $Certificate) {
        return
    }

    $helper = Join-Path ([System.IO.Path]::GetTempPath()) "breyta-trust-certificate.ps1"
    $cerFile = (Resolve-Path -LiteralPath $CerPath).Path
    $quotedCerFile = $cerFile -replace "'", "''"
    $helperBody = "Import-Certificate -FilePath '$quotedCerFile' -CertStoreLocation 'Cert:\LocalMachine\TrustedPeople' | Out-Null"
    Set-Content -LiteralPath $helper -Value $helperBody -Encoding UTF8

    Write-Host "Trusting the signing certificate for this machine (administrator approval needed once)..."
    try {
        $process = Start-Process -FilePath "powershell.exe" -Verb RunAs -Wait -PassThru -ArgumentList @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$helper`""
        )
    }
    catch {
        throw ("Trusting the certificate needs administrator approval once. Accept the " +
               "prompt, or import $cerFile into 'Local Machine\Trusted People' with " +
               "certlm.msc, then run this script again. Details: " + $_.Exception.Message)
    }
    finally {
        Remove-Item -LiteralPath $helper -Force -ErrorAction SilentlyContinue
    }

    if ($process.ExitCode -ne 0) {
        throw ("Importing the certificate failed with exit code $($process.ExitCode). " +
               "Import $cerFile into 'Local Machine\Trusted People' with certlm.msc, " +
               "then run this script again.")
    }

    if (-not (Test-MachineTrusted -Certificate $Certificate)) {
        throw ("The certificate is still not trusted for this machine. Import $cerFile " +
               "into 'Local Machine\Trusted People' with certlm.msc, then run this " +
               "script again.")
    }
}

function Remove-ExistingPackage {
    $existing = Get-AppxPackage -Name $packageName -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Write-Host "Removing the previous installation..."
        Remove-AppxPackage -Package $existing.PackageFullName
    }
}

function Copy-Payload {
    param([string]$Source, [string]$Destination)

    if (Test-Path -LiteralPath $Destination) {
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null

    try {
        Copy-Item -Path (Join-Path $Source "*") -Destination $Destination -Recurse -Force
    }
    catch {
        throw ("Could not copy the DLL. dllhost.exe may still have it loaded. " +
               "Close File Explorer windows, wait a few seconds, and run this script again. " +
               "Details: " + $_.Exception.Message)
    }
}

Assert-Requirements
Assert-Files
Assert-MachineTrust -Certificate (Get-SigningCertificate)

if (-not (Test-WordInstalled)) {
    $message = "Microsoft Word (Word.Application) was not found. Conversions will fail until Word is installed."
    if (-not $Force) {
        throw "$message Re-run with -Force to install anyway."
    }
    Write-Warning $message
}

Remove-ExistingPackage

Write-Host "Copying payload to $InstallRoot..."
Copy-Payload -Source $AppSource -Destination $InstallRoot

Write-Host "Registering the package for the current user..."
Add-AppxPackage -Path (Resolve-Path -LiteralPath $MsixPath).Path -ExternalLocation (Resolve-Path -LiteralPath $InstallRoot).Path

$installed = Get-AppxPackage -Name $packageName -ErrorAction SilentlyContinue
if ($null -eq $installed) {
    throw "Package registration failed: $packageName is not installed."
}

Write-Host ""
Write-Host "Installed $packageName version $($installed.Version)."
Write-Host "Right-click a .doc or .docx file and choose 'Convert to PDF'."

if ($RestartExplorer) {
    Write-Host "Restarting Explorer..."
    Stop-Process -Name explorer -Force
    Start-Sleep -Seconds 2
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
        Start-Process explorer.exe
    }
}
else {
    Write-Host "If the menu entry does not appear, restart Explorer or sign out and back in."
}
