#Requires -Version 5.1
<#
.SYNOPSIS
    Registers the DLL for a per-user COM smoke test, without a package.

.DESCRIPTION
    Writes HKCU\Software\Classes\CLSID\{...}\InprocServer32 so the class factory
    can be activated from PowerShell. This does not add the Explorer menu entry;
    that requires the sparse MSIX. Use it to verify DllGetClassObject and
    IClassFactory::CreateInstance while developing.

    Run with -Unregister to remove the keys again.

.PARAMETER DllPath
    Path to word2pdf_shell.dll. Defaults to the release build output.

.PARAMETER Unregister
    Remove the per-user registration instead of creating it.
#>
[CmdletBinding()]
param(
    [string]$DllPath = "",
    [switch]$Unregister
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$clsid = "{48342635-2425-407A-A39E-0D6D13B5FFD8}"
$key = "HKCU:\Software\Classes\CLSID\$clsid"

if ($Unregister) {
    if (Test-Path -LiteralPath $key) {
        Remove-Item -LiteralPath $key -Recurse -Force
        Write-Host "Removed $key"
    }
    else {
        Write-Host "Nothing to remove at $key"
    }
    return
}

if ([string]::IsNullOrEmpty($DllPath)) {
    $root = Split-Path -Parent $PSScriptRoot
    $DllPath = Join-Path $root "target\x86_64-pc-windows-msvc\release\word2pdf_shell.dll"
}

if (-not (Test-Path -LiteralPath $DllPath)) {
    throw "DLL not found: $DllPath. Build it first with cargo build --release --target x86_64-pc-windows-msvc."
}

$DllPath = (Resolve-Path -LiteralPath $DllPath).Path
$inprocKey = Join-Path $key "InprocServer32"

New-Item -Path $inprocKey -Force | Out-Null
Set-Item -Path $key -Value "Breyta Convert to PDF"
Set-Item -Path $inprocKey -Value $DllPath
New-ItemProperty -Path $inprocKey -Name "ThreadingModel" -Value "Apartment" -PropertyType String -Force | Out-Null

Write-Host "Registered $clsid ->"
Write-Host "  $DllPath"
Write-Host "Run .\scripts\test-com.ps1 to activate it."
