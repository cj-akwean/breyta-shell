#Requires -Version 5.1
<#
.SYNOPSIS
    Removes Breyta Shell for the current user and verifies nothing is left behind.

.DESCRIPTION
    Removes every Breyta.Shell package registration for the current user, deletes
    the per-user COM registration written by dev-register.ps1, deletes the copied
    payload, and optionally removes every CN=Breyta certificate from the
    CurrentUser and LocalMachine My/TrustedPeople/Root stores.

    Certificates are removed with System.Security.Cryptography.X509Certificates
    .X509Store (ReadWrite), not the Cert: provider. The provider tries to show a
    confirmation UI when CurrentUser\Root is edited, which fails with
    "The operation is on user root store and UI is not allowed". X509Store does
    not. LocalMachine stores need administrator rights, so all three LocalMachine
    stores are cleaned in ONE elevated pass instead of failing mid-loop with
    "Access is denied".

    A final verification pass reports every remaining package, payload folder,
    COM key, app-state folder, or CN=Breyta certificate. Documents and PDFs the
    user created are never touched.

.PARAMETER RemoveCertificate
    Also delete CN=Breyta code-signing certificates from CurrentUser and
    LocalMachine (My, TrustedPeople, Root). One UAC prompt covers all six stores.
    Without this switch the certificates are intentionally kept.

.PARAMETER InstallRoot
    Payload folder to delete. Defaults to %LOCALAPPDATA%\Breyta.Shell.

.PARAMETER RestartExplorer
    Restart Explorer after unregistering the package and before deleting the
    payload, so dllhost.exe releases the DLL. Explorer is running again when the
    script exits.
#>
[CmdletBinding()]
param(
    [switch]$RemoveCertificate,
    [string]$InstallRoot = "",
    [switch]$RestartExplorer
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$packageName = "Breyta.Shell"
$publisherSubject = "CN=Breyta"
$clsid = "{48342635-2425-407A-A39E-0D6D13B5FFD8}"
$devRegistrationKey = "HKCU:\Software\Classes\CLSID\$clsid"
$storeNames = @("My", "TrustedPeople", "Root")

if ([string]::IsNullOrEmpty($InstallRoot)) {
    $InstallRoot = Join-Path $env:LOCALAPPDATA $packageName
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Test-BreytaCertificate {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    if ($Certificate.Subject -eq $publisherSubject) {
        return $true
    }
    try {
        $simpleName = $Certificate.GetNameInfo(
            [System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
        return ($simpleName -eq "Breyta")
    }
    catch {
        return $false
    }
}

function Get-CertificateMatches {
    param(
        [string]$Name,
        [string]$Location
    )

    $store = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]$Name,
        [System.Security.Cryptography.X509Certificates.StoreLocation]$Location)
    try {
        $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
        return @($store.Certificates | Where-Object { Test-BreytaCertificate -Certificate $_ })
    }
    catch {
        return @()
    }
    finally {
        $store.Close()
    }
}

function Remove-CurrentUserCertificates {
    foreach ($name in $storeNames) {
        $store = [System.Security.Cryptography.X509Certificates.X509Store]::new(
            [System.Security.Cryptography.X509Certificates.StoreName]$name,
            [System.Security.Cryptography.X509Certificates.StoreLocation]::CurrentUser)
        try {
            $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
            $found = @($store.Certificates | Where-Object { Test-BreytaCertificate -Certificate $_ })
            foreach ($certificate in $found) {
                Write-Host ("  removing {0} from CurrentUser\{1}" -f $certificate.Thumbprint, $name)
                $store.Remove($certificate)
            }
        }
        catch {
            Write-Warning ("Could not clean CurrentUser\{0}: {1}" -f $name, $_.Exception.Message)
        }
        finally {
            $store.Close()
        }
    }
}

function Invoke-ElevatedScript {
    <#
        Runs a script block in Windows PowerShell elevated, once. -EncodedCommand
        avoids temp files (no TOCTOU window, no quoting problems, nothing to
        clean up).
    #>
    param([string]$Script)

    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Script))
    return Start-Process -FilePath "powershell.exe" -Verb RunAs -Wait -PassThru -ArgumentList @(
        "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $encoded
    )
}

function Remove-MachineCertificates {
    $machineMatches = @()
    foreach ($name in $storeNames) {
        $machineMatches += @(Get-CertificateMatches -Name $name -Location "LocalMachine")
    }

    if ($machineMatches.Count -eq 0) {
        Write-Host "No $publisherSubject certificates in LocalMachine stores."
        return
    }

    $script = @'
$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest
$subject = "CN=Breyta"
$removed = 0
foreach ($name in @("My", "TrustedPeople", "Root")) {
    $store = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]$name,
        [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
    try {
        $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $found = @($store.Certificates | Where-Object {
            $_.Subject -eq $subject -or
            $_.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) -eq "Breyta"
        })
        foreach ($certificate in $found) {
            $store.Remove($certificate)
            $removed++
        }
    }
    finally {
        $store.Close()
    }
}
Write-Output ("Removed {0} certificate(s) from LocalMachine." -f $removed)
exit 0
'@

    Write-Host ("Removing {0} certificate(s) from LocalMachine (one administrator prompt)..." -f $machineMatches.Count)
    try {
        $process = Invoke-ElevatedScript -Script $script
        if ($null -eq $process) {
            Write-Warning "The elevated removal did not run."
        }
        elseif ($process.ExitCode -ne 0) {
            Write-Warning ("The elevated removal exited with code {0}." -f $process.ExitCode)
        }
    }
    catch {
        Write-Warning ("Could not remove the machine-level certificates: {0}" -f $_.Exception.Message)
        Write-Warning ("Manual step: certlm.msc -> Personal / Trusted People / Trusted Root Certification Authorities -> delete '$publisherSubject'.")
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

function Remove-Payload {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return $true
    }

    $lastError = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            return $true
        }
        catch {
            $lastError = $_
            if ($attempt -lt 3) {
                Start-Sleep -Seconds (2 * $attempt)
            }
        }
    }

    Write-Warning "The payload is still locked: $($lastError.Exception.Message)"

    # A loaded DLL cannot be deleted, but its folder can usually be renamed. Do
    # that so the install path is free, then try to delete the quarantine.
    $quarantine = "{0}.old-{1}" -f $Path, (Get-Date -Format "yyyyMMddHHmmss")
    try {
        Rename-Item -LiteralPath $Path -NewName (Split-Path -Leaf $quarantine) -ErrorAction Stop
        Write-Warning "Moved the locked payload to $quarantine."
    }
    catch {
        Write-Warning "Could not move it out of the way either: $($_.Exception.Message)"
        return $false
    }

    try {
        Remove-Item -LiteralPath $quarantine -Recurse -Force -ErrorAction Stop
        return $true
    }
    catch {
        Write-Warning ("dllhost.exe (or explorer.exe) still holds the DLL. Sign out and back in, " +
            "then delete $quarantine. A reboot releases it too.")
        return $false
    }
}

function Remove-AppState {
    $stateRoot = Join-Path $env:LOCALAPPDATA "Packages"
    if (-not (Test-Path -LiteralPath $stateRoot)) {
        return
    }
    $folders = @(Get-ChildItem -LiteralPath $stateRoot -Directory -Filter "${packageName}_*" -ErrorAction SilentlyContinue)
    foreach ($folder in $folders) {
        try {
            Remove-Item -LiteralPath $folder.FullName -Recurse -Force -ErrorAction Stop
        }
        catch {
            Write-Warning ("Could not delete leftover app state {0}: {1}" -f $folder.FullName, $_.Exception.Message)
        }
    }
}

function Get-VerificationProblems {
    $problems = @()

    $packages = @(Get-AppxPackage -Name $packageName -ErrorAction SilentlyContinue)
    if ($packages.Count -gt 0) {
        $names = ($packages | ForEach-Object { $_.PackageFullName }) -join ", "
        $problems += "Package still registered: $names"
    }

    if (Test-Path -LiteralPath $InstallRoot) {
        $problems += "Payload folder still present: $InstallRoot"
    }

    $installParent = Split-Path -Parent $InstallRoot
    $installLeaf = Split-Path -Leaf $InstallRoot
    if ((Test-Path -LiteralPath $installParent) -and -not [string]::IsNullOrEmpty($installLeaf)) {
        $quarantined = @(Get-ChildItem -LiteralPath $installParent -Directory -Filter "$installLeaf.old-*" -ErrorAction SilentlyContinue)
        foreach ($folder in $quarantined) {
            $problems += "Quarantined payload still present: $($folder.FullName)"
        }
    }

    $stateRoot = Join-Path $env:LOCALAPPDATA "Packages"
    if (Test-Path -LiteralPath $stateRoot) {
        $states = @(Get-ChildItem -LiteralPath $stateRoot -Directory -Filter "${packageName}_*" -ErrorAction SilentlyContinue)
        foreach ($folder in $states) {
            $problems += "App state folder still present: $($folder.FullName)"
        }
    }

    if (Test-Path -LiteralPath $devRegistrationKey) {
        $problems += "Per-user COM registration still present: $devRegistrationKey"
    }

    if ($RemoveCertificate) {
        foreach ($location in @("CurrentUser", "LocalMachine")) {
            foreach ($name in $storeNames) {
                $found = @(Get-CertificateMatches -Name $name -Location $location)
                if ($found.Count -gt 0) {
                    $thumbprints = ($found | ForEach-Object { $_.Thumbprint }) -join ", "
                    $problems += ("{0}\{1} still holds {2} certificate(s): {3}" -f $location, $name, $found.Count, $thumbprints)
                }
            }
        }
    }

    return $problems
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

Write-Host "Removing $packageName..."

$packages = @(Get-AppxPackage -Name $packageName -ErrorAction SilentlyContinue)
if ($packages.Count -eq 0) {
    Write-Host "  not installed for this user."
}
foreach ($package in $packages) {
    try {
        Write-Host ("  unregistering {0}" -f $package.PackageFullName)
        Remove-AppxPackage -Package $package.PackageFullName -ErrorAction Stop
    }
    catch {
        Write-Warning ("Could not unregister {0}: {1}" -f $package.PackageFullName, $_.Exception.Message)
    }
}

if (Test-Path -LiteralPath $devRegistrationKey) {
    Write-Host "Removing the per-user COM registration..."
    Remove-Item -LiteralPath $devRegistrationKey -Recurse -Force
}

if ($RestartExplorer) {
    # Do this before deleting the payload: it makes dllhost.exe unload the DLL.
    Restart-Explorer
}

Write-Host "Deleting $InstallRoot..."
if (-not (Remove-Payload -Path $InstallRoot)) {
    Write-Warning "Some payload files could not be deleted; the verification below lists them."
}

Remove-AppState

if ($RemoveCertificate) {
    Write-Host "Removing $publisherSubject certificates..."
    Remove-CurrentUserCertificates
    Remove-MachineCertificates
}
else {
    Write-Host "Leaving $publisherSubject certificates in place (use -RemoveCertificate to remove them)."
}

$problems = @(Get-VerificationProblems)
Write-Host ""
Write-Host "Verification:"
if ($problems.Count -eq 0) {
    Write-Host "  OK: no package, no payload, no app state, no COM key."
    if ($RemoveCertificate) {
        Write-Host "  OK: no $publisherSubject certificate in any of the six stores."
    }
    else {
        Write-Host "  Note: $publisherSubject certificates were intentionally kept."
    }
    Write-Host ""
    Write-Host "Uninstalled. Documents and PDFs were not touched."
    if (-not $RestartExplorer) {
        Write-Host "Restart Explorer (or run this script with -RestartExplorer) to clear the menu entry now."
    }
}
else {
    foreach ($problem in $problems) {
        Write-Host ("  FAIL: {0}" -f $problem)
    }
    Write-Host ""
    throw "Uninstall did not finish cleanly. Resolve the items above and run this script again."
}
