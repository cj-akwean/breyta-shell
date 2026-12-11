#Requires -Version 5.1
<#
.SYNOPSIS
    Builds the self-contained BreytaShell-Release folder.

.DESCRIPTION
    Copies a signed MSIX, the external payload, the public signing certificate,
    the installer scripts, a double-clickable launcher, and the user-facing
    documentation into one folder that can be zipped and handed to an end user.

    Private keys are never copied. The script scans the finished folder for
    .pfx/.pvk/.key/.pem files and deletes the output if any are found.

.PARAMETER MsixPath
    Signed package. Defaults to dist\Breyta.Shell.msix.

.PARAMETER AppSource
    Payload folder. Defaults to dist\app.

.PARAMETER CerPath
    Public certificate. Defaults to certs\breyta-dev.cer. If it does not exist
    (CA-signed build), a certs\README.txt note is written instead.

.PARAMETER OutputDir
    Destination folder. Defaults to BreytaShell-Release in the repository root.

.PARAMETER Zip
    Also produce BreytaShell-Release.zip next to the folder.

.PARAMETER Force
    Replace an existing output folder.
#>
[CmdletBinding()]
param(
    [string]$MsixPath = "",
    [string]$AppSource = "",
    [string]$CerPath = "",
    [string]$OutputDir = "",
    [switch]$Zip,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$root = Split-Path -Parent $PSScriptRoot
$packageName = "Breyta.Shell"
$templateDir = Join-Path $PSScriptRoot "release"

if ([string]::IsNullOrEmpty($MsixPath)) { $MsixPath = Join-Path $root "dist\$packageName.msix" }
if ([string]::IsNullOrEmpty($AppSource)) { $AppSource = Join-Path $root "dist\app" }
if ([string]::IsNullOrEmpty($CerPath)) { $CerPath = Join-Path $root "certs\breyta-dev.cer" }
if ([string]::IsNullOrEmpty($OutputDir)) { $OutputDir = Join-Path $root "BreytaShell-Release" }

function Assert-FileExists {
    param([string]$Path, [string]$Label)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "$Label not found: $Path"
    }
}

function Test-PackageHasSignature {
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

function Expand-Template {
    param(
        [string]$Source,
        [string]$Destination,
        [hashtable]$Values,
        [System.Text.Encoding]$Encoding
    )

    $text = Get-Content -LiteralPath $Source -Raw
    foreach ($key in $Values.Keys) {
        $text = $text.Replace($key, [string]$Values[$key])
    }
    [System.IO.File]::WriteAllText($Destination, $text, $Encoding)
}

function Write-Sha256Sums {
    param([string]$Folder, [string[]]$RelativePaths)

    $lines = @()
    foreach ($relative in $RelativePaths) {
        $full = Join-Path $Folder $relative
        if (Test-Path -LiteralPath $full) {
            $hash = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
            $lines += ("{0}  {1}" -f $hash.ToLowerInvariant(), $relative)
        }
    }
    $content = ($lines -join "`r`n") + "`r`n"
    [System.IO.File]::WriteAllText((Join-Path $Folder "SHA256SUMS.txt"), $content, [System.Text.Encoding]::ASCII)
}

# ---------------------------------------------------------------------------
# Validate inputs
# ---------------------------------------------------------------------------

Assert-FileExists -Path $MsixPath -Label "MSIX package"
Assert-FileExists -Path (Join-Path $AppSource "word2pdf_shell.dll") -Label "Shell DLL"
Assert-FileExists -Path (Join-Path $AppSource "Assets\Logo.png") -Label "Payload logo"
Assert-FileExists -Path (Join-Path $templateDir "README.txt") -Label "Bundle README template"
Assert-FileExists -Path (Join-Path $templateDir "SECURITY.md") -Label "Bundle security template"
Assert-FileExists -Path (Join-Path $templateDir "Install-BreytaShell.cmd") -Label "Bundle launcher"
Assert-FileExists -Path (Join-Path $root "LICENSE") -Label "LICENSE"
Assert-FileExists -Path (Join-Path $root "THIRD_PARTY_NOTICES.md") -Label "Third-party notices"
Assert-FileExists -Path (Join-Path $root "docs\SECURITY-AUDIT.md") -Label "Security audit"

$manifestPath = Join-Path $root "AppxManifest.xml"
Assert-FileExists -Path $manifestPath -Label "App manifest"
[xml]$manifest = Get-Content -LiteralPath $manifestPath -Raw
$version = [string]$manifest.Package.Identity.Version

$resolvedMsix = (Resolve-Path -LiteralPath $MsixPath).Path
$signature = Get-AuthenticodeSignature -FilePath $resolvedMsix
$signer = $signature.SignerCertificate

if ($null -eq $signer) {
    $unsupported = ($signature.Status -eq "NotSupportedFileFormat") -or
                   ($signature.Status -eq "Incompatible")
    if ($unsupported -and (Test-PackageHasSignature -Path $resolvedMsix) -and
        (Test-Path -LiteralPath $CerPath)) {
        # Get-AuthenticodeSignature cannot read MSIX on some Windows builds.
        # build.ps1 already verified the package with signtool and exported the
        # matching public certificate, so use it for the bundle metadata.
        $signer = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
            (Resolve-Path -LiteralPath $CerPath).Path)
        Write-Warning ("This machine cannot read the MSIX signature; using $CerPath as the " +
                       "signer. Add-AppxPackage still validates the package at install time.")
    }
    else {
        throw "The MSIX is not signed. Run .\scripts\build.ps1 without -SkipSign before bundling."
    }
}

if ($signature.Status -ne "Valid") {
    Write-Warning ("Signature status on this machine is '$($signature.Status)'. The bundle can " +
                   "still be published, but trust it only after the certificate is trusted.")
}

# Refuse to wipe the repository or the scripts folder by accident.
$fullOutput = [System.IO.Path]::GetFullPath($OutputDir).TrimEnd('\')
$fullRoot = [System.IO.Path]::GetFullPath($root).TrimEnd('\')
$fullScripts = [System.IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\')
if (($fullOutput -eq $fullRoot) -or ($fullOutput -eq $fullScripts) -or
    $fullRoot.StartsWith($fullOutput + '\') -or $fullScripts.StartsWith($fullOutput + '\')) {
    throw "Refusing to use $OutputDir as the release folder; choose a dedicated subfolder."
}

if (Test-Path -LiteralPath $OutputDir) {
    if (-not $Force) {
        throw "Output folder already exists: $OutputDir. Re-run with -Force to replace it."
    }
    Remove-Item -LiteralPath $OutputDir -Recurse -Force
}

New-Item -ItemType Directory -Path (Join-Path $OutputDir "app\Assets") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $OutputDir "certs") -Force | Out-Null

# ---------------------------------------------------------------------------
# Copy the release contents
# ---------------------------------------------------------------------------

Copy-Item -LiteralPath $MsixPath -Destination (Join-Path $OutputDir "$packageName.msix")
Copy-Item -LiteralPath (Join-Path $AppSource "word2pdf_shell.dll") -Destination (Join-Path $OutputDir "app\word2pdf_shell.dll")
Copy-Item -LiteralPath (Join-Path $AppSource "Assets\Logo.png") -Destination (Join-Path $OutputDir "app\Assets\Logo.png")
Copy-Item -LiteralPath (Join-Path $PSScriptRoot "install.ps1") -Destination (Join-Path $OutputDir "install.ps1")
Copy-Item -LiteralPath (Join-Path $PSScriptRoot "uninstall.ps1") -Destination (Join-Path $OutputDir "uninstall.ps1")
Copy-Item -LiteralPath (Join-Path $root "LICENSE") -Destination (Join-Path $OutputDir "LICENSE.txt")
Copy-Item -LiteralPath (Join-Path $root "THIRD_PARTY_NOTICES.md") -Destination (Join-Path $OutputDir "THIRD_PARTY_NOTICES.txt")
Copy-Item -LiteralPath (Join-Path $root "docs\SECURITY-AUDIT.md") -Destination (Join-Path $OutputDir "SECURITY-AUDIT.md")

# A .cmd with a UTF-8 BOM fails with "'i>>>?@echo off' is not recognized".
# Force ASCII and CRLF so it runs from a bare double-click.
$launcherText = Get-Content -LiteralPath (Join-Path $templateDir "Install-BreytaShell.cmd") -Raw
$launcherText = ($launcherText -replace "`r`n", "`n") -replace "`n", "`r`n"
[System.IO.File]::WriteAllText(
    (Join-Path $OutputDir "Install-BreytaShell.cmd"),
    $launcherText,
    [System.Text.Encoding]::ASCII)

if (Test-Path -LiteralPath $CerPath) {
    Copy-Item -LiteralPath $CerPath -Destination (Join-Path $OutputDir "certs\breyta-dev.cer")
}
else {
    $note = @"
No certificate is bundled.

This package is signed by a CA-issued certificate whose chain must already be
trusted by Windows. install.ps1 does not import anything into
Local Machine\Trusted People in this case.
"@
    [System.IO.File]::WriteAllText((Join-Path $OutputDir "certs\README.txt"), $note, [System.Text.Encoding]::ASCII)
}

$values = @{
    "@CERT_THUMBPRINT@" = $signer.Thumbprint
    "@CERT_SUBJECT@" = $signer.Subject
    "@CERT_NOTAFTER@" = $signer.NotAfter.ToString("yyyy-MM-dd")
    "@PACKAGE_VERSION@" = $version
    "@BUILD_DATE@" = (Get-Date).ToString("yyyy-MM-dd")
}

Expand-Template -Source (Join-Path $templateDir "README.txt") `
    -Destination (Join-Path $OutputDir "README.txt") `
    -Values $values `
    -Encoding ([System.Text.Encoding]::ASCII)

Expand-Template -Source (Join-Path $templateDir "SECURITY.md") `
    -Destination (Join-Path $OutputDir "SECURITY.md") `
    -Values $values `
    -Encoding ([System.Text.UTF8Encoding]::new($false))

# ---------------------------------------------------------------------------
# Safety checks and hashes
# ---------------------------------------------------------------------------

$privateFiles = @(Get-ChildItem -LiteralPath $OutputDir -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension.ToLowerInvariant() -in @(".pfx", ".pvk", ".key", ".pem") })

if ($privateFiles.Count -gt 0) {
    $names = ($privateFiles | ForEach-Object { $_.FullName }) -join ", "
    Remove-Item -LiteralPath $OutputDir -Recurse -Force
    throw "Refusing to publish private key material: $names"
}

$hashedFiles = @(
    "$packageName.msix",
    "app\word2pdf_shell.dll",
    "app\Assets\Logo.png",
    "certs\breyta-dev.cer",
    "install.ps1",
    "uninstall.ps1",
    "Install-BreytaShell.cmd"
)
Write-Sha256Sums -Folder $OutputDir -RelativePaths $hashedFiles

if ($Zip) {
    $zipPath = "$OutputDir.zip"
    if (Test-Path -LiteralPath $zipPath) {
        Remove-Item -LiteralPath $zipPath -Force
    }
    Compress-Archive -Path (Join-Path $OutputDir "*") -DestinationPath $zipPath -CompressionLevel Optimal
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

Write-Host ""
Write-Host "Release bundle ready."
Write-Host "  folder  : $OutputDir"
if ($Zip) { Write-Host "  archive : $OutputDir.zip" }
Write-Host "  version : $version"
Write-Host "  signer  : $($signer.Subject)"
Write-Host "  thumbprint: $($signer.Thumbprint)"
if (-not (Test-Path -LiteralPath (Join-Path $OutputDir "certs\breyta-dev.cer"))) {
    Write-Host "  cert    : CA-signed; no certificate bundled"
}
