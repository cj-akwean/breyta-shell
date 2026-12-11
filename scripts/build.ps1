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

.PARAMETER CertificateThumbprint
    Sign with an existing certificate from CurrentUser\My (for example a
    CA-issued code-signing certificate). The subject must match the manifest
    publisher exactly.

.PARAMETER PfxPath
    Sign directly from a PFX file instead of a store certificate. Use
    -PfxPassword (a SecureString) when the PFX is protected. The PFX is never
    copied into the repository, dist\, or the release bundle.

.PARAMETER PfxPassword
    SecureString password for -PfxPath. Prefer:
      -PfxPassword (Read-Host -AsSecureString)

.PARAMETER TimestampUrl
    RFC 3161 timestamp server, for example http://timestamp.digicert.com. Used
    with /tr and /td SHA256. Defaults to DigiCert for CA/PFX builds and to no
    timestamp for self-signed development builds.

.PARAMETER NoTimestamp
    Never timestamp, even for a CA/PFX build.

.PARAMETER Bundle
    After a successful signed build, run scripts\package-release.ps1 to produce
    the self-contained BreytaShell-Release folder.
#>
[CmdletBinding()]
param(
    [ValidateSet("Release", "Debug")]
    [string]$Configuration = "Release",

    [string]$CertificateThumbprint = "",

    [string]$PfxPath = "",

    [System.Security.SecureString]$PfxPassword,

    [string]$TimestampUrl = "",

    [switch]$NoTimestamp,

    [switch]$SkipSign,

    [switch]$Bundle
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
$defaultTimestampUrl = "http://timestamp.digicert.com"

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

function Test-CertificateIsAuthority {
    <#
        True when the certificate carries the basic constraint CA=true. A MSIX
        signing certificate has to be a self-signed authority: without the
        constraint it can still sign, but no chain ever reaches a trusted root,
        so both `signtool verify` and `Add-AppxPackage` reject the result.
    #>
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    $constraints = $Certificate.Extensions |
        Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] } |
        Select-Object -First 1

    return ($null -ne $constraints) -and $constraints.CertificateAuthority
}

function ConvertTo-PlainText {
    param([System.Security.SecureString]$Secure)

    if ($null -eq $Secure) {
        return ""
    }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Test-CertificateIsSelfSigned {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    $subject = [Convert]::ToBase64String($Certificate.SubjectName.RawData)
    $issuer = [Convert]::ToBase64String($Certificate.IssuerName.RawData)
    return ($subject -eq $issuer)
}

function Get-ManifestPublisher {
    [xml]$manifest = Get-Content -LiteralPath (Join-Path $root "AppxManifest.xml") -Raw
    return [string]$manifest.Package.Identity.Publisher
}

function Get-SigningMaterial {
    <#
        Chooses one of three paths: explicit PFX, explicit thumbprint in
        CurrentUser\My, or the existing zero-cost self-signed CN=Breyta flow.
        Returns the certificate plus the PFX data signtool needs.
    #>
    if ((-not [string]::IsNullOrEmpty($CertificateThumbprint)) -and
        (-not [string]::IsNullOrEmpty($PfxPath))) {
        throw "Use either -CertificateThumbprint or -PfxPath, not both."
    }

    if (($null -ne $PfxPassword) -and [string]::IsNullOrEmpty($PfxPath)) {
        throw "-PfxPassword requires -PfxPath."
    }

    if (-not [string]::IsNullOrEmpty($PfxPath)) {
        if (-not (Test-Path -LiteralPath $PfxPath)) {
            throw "PFX not found: $PfxPath"
        }
        $resolved = (Resolve-Path -LiteralPath $PfxPath).Path
        $secure = $PfxPassword
        if ($null -eq $secure) {
            $secure = New-Object System.Security.SecureString
        }
        try {
            $certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
                $resolved,
                $secure,
                [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
        }
        catch {
            throw "Could not open $resolved. Check -PfxPassword. Details: $($_.Exception.Message)"
        }
        return [pscustomobject]@{
            Certificate = $certificate
            PfxPath = $resolved
            Password = (ConvertTo-PlainText -Secure $PfxPassword)
        }
    }

    if (-not [string]::IsNullOrEmpty($CertificateThumbprint)) {
        $certificate = Get-ChildItem Cert:\CurrentUser\My |
            Where-Object { $_.Thumbprint -eq $CertificateThumbprint } |
            Select-Object -First 1
        if ($null -eq $certificate) {
            throw "Certificate $CertificateThumbprint was not found in CurrentUser\My."
        }
        if (-not $certificate.HasPrivateKey) {
            throw "Certificate $CertificateThumbprint has no private key. Import the PFX or use -PfxPath."
        }
        return [pscustomobject]@{
            Certificate = $certificate
            PfxPath = ""
            Password = ""
        }
    }

    $certificate = Get-OrCreateSigningCertificate -Subject $publisherSubject
    return [pscustomobject]@{
        Certificate = $certificate
        PfxPath = ""
        Password = ""
    }
}

function Get-OrCreateSigningCertificate {
    param([string]$Subject)

    $existing = Get-ChildItem Cert:\CurrentUser\My |
        Where-Object {
            $_.Subject -eq $Subject -and
            $_.HasPrivateKey -and
            (Test-CertificateIsAuthority -Certificate $_)
        } |
        Sort-Object -Property NotAfter -Descending |
        Select-Object -First 1

    if ($null -ne $existing) {
        return $existing
    }

    Write-Host "Creating development code-signing certificate ($Subject)..."
    $created = New-SelfSignedCertificate `
        -Type Custom `
        -Subject $Subject `
        -KeyUsage DigitalSignature `
        -KeyExportPolicy Exportable `
        -FriendlyName "Breyta Shell development signing" `
        -CertStoreLocation Cert:\CurrentUser\My `
        -TextExtension @(
            "2.5.29.37={text}1.3.6.1.5.5.7.3.3",
            "2.5.29.19={text}"
        )

    return $created
}

function Trust-Certificate {
    <#
        Sideloading needs the certificate in TrustedPeople; building a chain for
        `signtool verify` needs the self-signed certificate in Root as well.
    #>
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    $imported = $false

    # Rewrite the .cer every run: the store may still hold the export of an
    # earlier development certificate, and importing stale bytes would trust the
    # wrong key.
    Export-Certificate -Cert $Certificate -FilePath $cerPath -Force | Out-Null

    foreach ($store in @("TrustedPeople", "Root")) {
        $alreadyThere = Get-ChildItem "Cert:\CurrentUser\$store" |
            Where-Object { $_.Thumbprint -eq $Certificate.Thumbprint } |
            Select-Object -First 1
        if ($null -ne $alreadyThere) {
            continue
        }

        Import-Certificate -FilePath $cerPath -CertStoreLocation "Cert:\CurrentUser\$store" | Out-Null
        $imported = $true
    }

    if ($imported) {
        Write-Host "Trusted the development certificate for the current user (TrustedPeople, Root)."
    }
}

Assert-WindowsX64

if ($Bundle -and $SkipSign) {
    throw "-Bundle requires a signed package; remove -SkipSign."
}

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

$material = Get-SigningMaterial
$certificate = $material.Certificate

# Appx requires the package Publisher to equal the signing certificate subject
# exactly. Fail here instead of with a cryptic Add-AppxPackage error.
$expectedPublisher = Get-ManifestPublisher
if ($certificate.Subject -ne $expectedPublisher) {
    throw (("The signing certificate subject '{0}' does not match the manifest publisher '{1}'. " +
            "Windows requires an exact match. Use a certificate with that subject, or update " +
            "AppxManifest.xml and the package identity together.") -f $certificate.Subject, $expectedPublisher)
}

$selfSigned = Test-CertificateIsSelfSigned -Certificate $certificate

if ($selfSigned) {
    # Exports the public cert, then trusts it in CurrentUser\TrustedPeople and
    # CurrentUser\Root so signtool verify can build a chain.
    Trust-Certificate -Certificate $certificate
}
else {
    # A CA-issued certificate already chains to a trusted root. Only export the
    # public part; never import a CA certificate or its private key into a store.
    Export-Certificate -Cert $certificate -FilePath $cerPath -Force | Out-Null
    Write-Host "CA-issued signing certificate; skipping CurrentUser trust imports."
}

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

    $timestamp = $TimestampUrl
    if ($NoTimestamp) {
        $timestamp = ""
    }
    elseif ([string]::IsNullOrEmpty($timestamp) -and -not $selfSigned) {
        $timestamp = $defaultTimestampUrl
    }

    $signArguments = @("sign", "/fd", "SHA256")
    if (-not [string]::IsNullOrEmpty($material.PfxPath)) {
        $signArguments += @("/f", $material.PfxPath)
        if (-not [string]::IsNullOrEmpty($material.Password)) {
            # Appears briefly in the local command line; prefer -CertificateThumbprint
            # with the certificate already imported when that matters.
            $signArguments += @("/p", $material.Password)
        }
    }
    else {
        $signArguments += @("/sha1", $certificate.Thumbprint)
    }

    if (-not [string]::IsNullOrEmpty($timestamp)) {
        $signArguments += @("/tr", $timestamp, "/td", "SHA256")
        Write-Host "Signing package (RFC 3161 timestamp: $timestamp)..."
    }
    else {
        Write-Host "Signing package (no timestamp)..."
    }
    $signArguments += $msixPath

    & $signTool @signArguments
    if ($LASTEXITCODE -ne 0) {
        throw "SignTool failed with exit code $LASTEXITCODE."
    }

    & $signTool verify /pa $msixPath
    if ($LASTEXITCODE -ne 0) {
        throw ("The produced package did not verify. For a self-signed build, confirm " +
               "CN=Breyta is in CurrentUser\My, TrustedPeople and Root, then run the build " +
               "again. For a CA-signed build, confirm the issuing root is trusted on this " +
               "machine.")
    }
}

if ($Bundle) {
    $bundler = Join-Path $PSScriptRoot "package-release.ps1"
    if (-not (Test-Path -LiteralPath $bundler)) {
        throw "Release bundler not found: $bundler"
    }
    & $bundler -MsixPath $msixPath -AppSource $appDir -CerPath $cerPath -Force
}

Write-Host ""
Write-Host "Done."
Write-Host "  package : $msixPath"
Write-Host "  payload : $appDir"
Write-Host ""
Write-Host "Install for the current user with:"
Write-Host "  .\scripts\install.ps1"
