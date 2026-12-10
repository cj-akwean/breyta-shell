#Requires -Version 5.1
<#
.SYNOPSIS
    Removes Breyta Shell for the current user.

.DESCRIPTION
    Unregisters the sparse package and deletes the copied payload. It never
    touches documents, folders, or PDFs the user created.

.PARAMETER RemoveCertificate
    Also deletes the development signing certificate (CN=Breyta) from
    CurrentUser\My, CurrentUser\TrustedPeople and CurrentUser\Root.

.PARAMETER RestartExplorer
    Restart Explorer at the end so the menu entry disappears immediately.
#>
[CmdletBinding()]
param(
    [switch]$RemoveCertificate,
    [switch]$RestartExplorer
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$packageName = "Breyta.Shell"
$publisherSubject = "CN=Breyta"
$installRoot = Join-Path $env:LOCALAPPDATA "Breyta.Shell"

$installed = Get-AppxPackage -Name $packageName -ErrorAction SilentlyContinue
if ($null -ne $installed) {
    Write-Host "Removing $packageName..."
    Remove-AppxPackage -Package $installed.PackageFullName
}
else {
    Write-Host "$packageName was not installed."
}

if (Test-Path -LiteralPath $installRoot) {
    Write-Host "Deleting $installRoot..."
    try {
        Remove-Item -LiteralPath $installRoot -Recurse -Force
    }
    catch {
        Write-Warning "Could not delete $installRoot. dllhost.exe may still hold the DLL; sign out and delete it manually. Details: $($_.Exception.Message)"
    }
}

if ($RemoveCertificate) {
    foreach ($store in @("My", "TrustedPeople", "Root")) {
        $certificates = Get-ChildItem "Cert:\CurrentUser\$store" |
            Where-Object { $_.Subject -eq $publisherSubject }

        foreach ($certificate in $certificates) {
            Write-Host "Removing certificate $($certificate.Thumbprint) from CurrentUser\$store..."
            Remove-Item -LiteralPath $certificate.PSPath -Force
        }
    }

    # install.ps1 trusts the certificate for the machine so the AppX Deployment
    # Service accepts the package; removing it needs administrator approval.
    $machineCertificates = @(
        Get-ChildItem "Cert:\LocalMachine\TrustedPeople" -ErrorAction SilentlyContinue |
            Where-Object { $_.Subject -eq $publisherSubject }
    )
    if ($machineCertificates.Count -gt 0) {
        $thumbprints = ($machineCertificates | ForEach-Object { $_.Thumbprint }) -join "', '"
        $helper = Join-Path ([System.IO.Path]::GetTempPath()) "breyta-untrust-certificate.ps1"
        $helperBody = "foreach (`$thumbprint in @('$thumbprints')) { " +
            "Get-ChildItem 'Cert:\LocalMachine\TrustedPeople' | " +
            "Where-Object { `$_.Thumbprint -eq `$thumbprint } | Remove-Item -Force }"
        Set-Content -LiteralPath $helper -Value $helperBody -Encoding UTF8

        Write-Host "Removing the machine-level certificate trust (administrator approval needed)..."
        try {
            $process = Start-Process -FilePath "powershell.exe" -Verb RunAs -Wait -PassThru -ArgumentList @(
                "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$helper`""
            )
            if ($process.ExitCode -ne 0) {
                Write-Warning "Removing the machine trust failed with exit code $($process.ExitCode). Delete '$publisherSubject' from 'Local Machine\Trusted People' with certlm.msc."
            }
        }
        catch {
            Write-Warning "Removing the machine trust needs administrator approval. Delete '$publisherSubject' from 'Local Machine\Trusted People' with certlm.msc. Details: $($_.Exception.Message)"
        }
        finally {
            Remove-Item -LiteralPath $helper -Force -ErrorAction SilentlyContinue
        }
    }
}

$remaining = Get-AppxPackage -Name $packageName -ErrorAction SilentlyContinue
if ($null -ne $remaining) {
    throw "Uninstall did not complete: $packageName is still registered."
}

Write-Host ""
Write-Host "Uninstalled. Documents and PDFs were not touched."

if ($RestartExplorer) {
    Stop-Process -Name explorer -Force
    Start-Sleep -Seconds 2
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
        Start-Process explorer.exe
    }
}
else {
    Write-Host "Restart Explorer to clear the menu entry immediately."
}
