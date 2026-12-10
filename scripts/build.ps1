#Requires -Version 5.1
<#
.SYNOPSIS
    Builds the Breyta Shell DLL and packs the signed sparse MSIX.

.DESCRIPTION
    Produces:
      dist\app\word2pdf_shell.dll        external location payload
      dist\app\Assets\Logo.png
      dist\package\AppxManifest.xml      manifest only (sparse package)
      dist\package\Assets\Logo.png       package logo referenced by the manifest
      dist\Breyta.Shell.msix             signed package

    The first run creates a development code-signing certificate (CN=Breyta),
    trusts it for the current user, and reuses it afterwards.

.PARAMETER Configuration
    Cargo profile to build. Release by default.

.PARAMETER SkipSign
    Pack the MSIX without signing it (useful for inspecting output).
#>
[CmdletBinding()]
param(
    [ValidateSet("Release", "Debug")]
    [string]$Configuration = "Release",

    [switch]$SkipSign
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$root = Split-Path -Parent $PSScriptRoot
$target = "x86_64-pc-windows-msvc"
$dllName = "word2pdf_shell.dll"
$packageName = "Breyta.Shell"
$publisherSubject = "CN=Breyta"

$dist = Join-Path $root "dist"
$appDir = Join-Path $dist "app"
$packageDir = Join-Path $dist "package"
$msixPath = Join-Path $dist "$packageName.msix"
$certDir = Join-Path $root "certs"
$cerPath = Join-Path $certDir "breyta-dev.cer"

function Assert-WindowsX64 {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw "This script builds a Windows package; run it on Windows 11 x64."
    }
    if (-not [Environment]::Is64BitOperatingSystem) {
        throw "Breyta Shell v1 supports Windows 11 x64 only."
    }
}

function Get-SdkTool {
    <#
        Finds the newest Windows SDK copy of a tool under
        %ProgramFiles(x86)%\Windows Kits\10\bin\<version>\x64\.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    $kitsRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin"
    if (-not (Test-Path -LiteralPath $kitsRoot)) {
        throw "Windows SDK not found at $kitsRoot. Install the Windows 10/11 SDK (MakeAppx and SignTool)."
    }

    $candidates = @(
        Get-ChildItem -LiteralPath $kitsRoot -Directory |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName "x64\$Name") } |
            Sort-Object -Property @{ Expression = {
                try { [version]$_.Name } catch { [version]"0.0.0.0" }
            } }
    )

    if ($candidates.Count -eq 0) {
        throw "$Name was not found under $kitsRoot."
    }

    return (Join-Path $candidates[-1].FullName "x64\$Name")
}

function Get-OrCreateSigningCertificate {
    param([string]$Subject)

    $existing = Get-ChildItem Cert:\CurrentUser\My |
        Where-Object { $_.Subject -eq $Subject -and $_.HasPrivateKey } |
        Sort-Object -Property NotAfter -Descending |
        Select-Object -First 1

    if ($null -ne $existing) {
        return $existing
    }

    Write-Host "Creating development code-signing certificate ($Subject)..."
    $created = New-SelfSignedCertificate `
        -Type CodeSigningCert `
        -Subject $Subject `
        -KeyUsage DigitalSignature `
        -KeyExportPolicy Exportable `
        -FriendlyName "Breyta Shell development signing" `
        -CertStoreLocation Cert:\CurrentUser\My

    return $created
}

function Trust-Certificate {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    $alreadyTrusted = Get-ChildItem Cert:\CurrentUser\TrustedPeople |
        Where-Object { $_.Thumbprint -eq $Certificate.Thumbprint } |
        Select-Object -First 1

    if ($null -eq $alreadyTrusted) {
        Export-Certificate -Cert $Certificate -FilePath $cerPath -Force | Out-Null
        Import-Certificate -FilePath $cerPath -CertStoreLocation Cert:\CurrentUser\TrustedPeople | Out-Null
        Write-Host "Trusted the development certificate for the current user."
    }
}

Assert-WindowsX64

$cargoArguments = @("build", "--target", $target)
$cargoProfile = "debug"
if ($Configuration -eq "Release") {
    $cargoArguments += "--release"
    $cargoProfile = "release"
}

Push-Location $root
try {
    Write-Host "Building $Configuration DLL for $target..."
    & cargo @cargoArguments
    if ($LASTEXITCODE -ne 0) {
        throw "cargo build failed with exit code $LASTEXITCODE."
    }
}
finally {
    Pop-Location
}

$builtDll = Join-Path $root "target\$target\$cargoProfile\$dllName"
if (-not (Test-Path -LiteralPath $builtDll)) {
    throw "Expected DLL not found: $builtDll"
}

Write-Host "Staging package layout in dist\..."
if (Test-Path -LiteralPath $dist) {
    Remove-Item -LiteralPath $dist -Recurse -Force
}
New-Item -ItemType Directory -Path (Join-Path $appDir "Assets") -Force | Out-Null
New-Item -ItemType Directory -Path $packageDir -Force | Out-Null

Copy-Item -LiteralPath $builtDll -Destination $appDir
Copy-Item -LiteralPath (Join-Path $root "Assets\Logo.png") -Destination (Join-Path $appDir "Assets\Logo.png")
Copy-Item -LiteralPath (Join-Path $root "AppxManifest.xml") -Destination (Join-Path $packageDir "AppxManifest.xml")

# The manifest references the logo by package-relative path, so the package
# needs its own copy even though the binaries stay in the external location.
New-Item -ItemType Directory -Path (Join-Path $packageDir "Assets") -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $root "Assets\Logo.png") -Destination (Join-Path $packageDir "Assets\Logo.png")

if (-not (Test-Path -LiteralPath $certDir)) {
    New-Item -ItemType Directory -Path $certDir -Force | Out-Null
}

$certificate = Get-OrCreateSigningCertificate -Subject $publisherSubject
Trust-Certificate -Certificate $certificate

$makeAppx = Get-SdkTool -Name "makeappx.exe"
Write-Host "Packing sparse MSIX (no payload; external content)..."
& $makeAppx pack /o /d $packageDir /nv /p $msixPath
if ($LASTEXITCODE -ne 0) {
    throw "MakeAppx failed with exit code $LASTEXITCODE."
}

if ($SkipSign) {
    Write-Warning "Skipped signing; Add-AppxPackage will reject this package."
}
else {
    $signTool = Get-SdkTool -Name "signtool.exe"
    Write-Host "Signing package with the development certificate..."
    & $signTool sign /fd SHA256 /sha1 $certificate.Thumbprint $msixPath
    if ($LASTEXITCODE -ne 0) {
        throw "SignTool failed with exit code $LASTEXITCODE."
    }

    & $signTool verify /pa $msixPath
    if ($LASTEXITCODE -ne 0) {
        throw "The produced package did not verify."
    }
}

Write-Host ""
Write-Host "Done."
Write-Host "  package : $msixPath"
Write-Host "  payload : $appDir"
Write-Host ""
Write-Host "Install for the current user with:"
Write-Host "  .\scripts\install.ps1"
