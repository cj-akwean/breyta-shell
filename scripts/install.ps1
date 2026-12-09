#Requires -Version 5.1
<#
.SYNOPSIS
    Installs Breyta Shell for the current user. No administrator rights needed.

.DESCRIPTION
    Copies the external payload to %LOCALAPPDATA%\Breyta.Shell\app, registers the
    sparse MSIX with that folder as the external location, and verifies the
    result. Re-running the script upgrades an existing installation.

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
