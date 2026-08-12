<#
.SYNOPSIS
    Builds DSOptLauncher.exe and puts it in the project root.

.DESCRIPTION
    The launcher is the entry point of DSOpt, so this has to be reproducible by
    anyone holding the repository - the .exe itself is not tracked in git (it is
    a self-contained build, and a signed binary is not source).

    Requires the .NET SDK: https://dotnet.microsoft.com/download

.PARAMETER Thumbprint
    Authenticode-sign the result with the code-signing certificate that has this
    thumbprint. Looks in Cert:\CurrentUser\My, then Cert:\LocalMachine\My.

    Signing is the whole reason this program exists rather than a .bat file, but
    it is optional here: an unsigned local build runs perfectly well.

.PARAMETER TimestampServer
    RFC 3161 timestamp URL. Without a timestamp the signature stops verifying
    the day the certificate expires, so this defaults to DigiCert's.

.PARAMETER NoAot
    Skip the native (ahead-of-time) build even when the C++ build tools are
    installed, and produce the portable single-file build instead.

    The two are interchangeable; the native one is simply better where it can be
    had - about 1.8 MB against 12 MB, no runtime to unpack at startup, and
    nothing written to %TEMP% by a tool whose job includes emptying %TEMP%. Use
    this if you want the build to match what a machine without Visual Studio
    produces.

.EXAMPLE
    .\Launcher\Build.ps1

.EXAMPLE
    .\Launcher\Build.ps1 -Thumbprint A1B2C3D4E5F6...
#>

[CmdletBinding()]
param(
    [string]$Thumbprint,
    [string]$TimestampServer = 'http://timestamp.digicert.com',
    [switch]$NoAot
)

$ErrorActionPreference = 'Stop'

$launcherDir = $PSScriptRoot
$root        = Split-Path $launcherDir -Parent
$project     = Join-Path $launcherDir 'DSOptLauncher.csproj'
$target      = Join-Path $root 'DSOptLauncher.exe'

if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    throw 'The .NET SDK was not found. Install it from https://dotnet.microsoft.com/download'
}

# --- Native, or portable? ----------------------------------------------------
# Ahead-of-time compilation needs the MSVC linker, which ships with Visual
# Studio and the standalone Build Tools. vswhere is the supported way to ask,
# and it lives at a fixed path precisely so that scripts like this one can find
# it without already knowing where Visual Studio went.
$aot = $false
if (-not $NoAot) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $vswhere) {
        $vs = & $vswhere -latest -products * `
                         -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
                         -property installationPath 2>$null
        if ($vs) {
            $aot = $true

            # The ILCompiler targets shell out to vswhere by name to locate the
            # linker, so its own folder has to be reachable through PATH. It is
            # not there by default, and the build fails late and cryptically
            # ("'vswhere.exe' is not recognized") when it is missing.
            $env:PATH = (Split-Path $vswhere -Parent) + ';' + $env:PATH
        }
    }
}

Write-Host ''
if ($aot) {
    Write-Host '  Publishing DSOptLauncher (native)...' -ForegroundColor Cyan
} else {
    Write-Host '  Publishing DSOptLauncher (single file)...' -ForegroundColor Cyan
    if (-not $NoAot) {
        Write-Host '  The C++ build tools were not found, so this is not a native build.' -ForegroundColor DarkGray
    }
}

# The Release properties in the .csproj carry the rest: win-x64, self-contained,
# trimmed. -o keeps the output out of the default publish\ subfolder so the copy
# below has one predictable path to read.
# Not $args: that is an automatic variable, and assigning to it is the same
# trap Core\DSOpt.ps1 avoids by not naming its parameter -Profile.
$out         = Join-Path $launcherDir 'bin\publish'
$publishArgs = @($project, '-c', 'Release', '-o', $out, '--nologo')
if ($aot) { $publishArgs += '-p:PublishAot=true' }

dotnet publish @publishArgs
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE." }

$built = Join-Path $out 'DSOptLauncher.exe'
if (-not (Test-Path -LiteralPath $built)) { throw "The build produced no DSOptLauncher.exe in $out." }

if ($Thumbprint) {
    Write-Host '  Signing...' -ForegroundColor Cyan

    $cert = Get-ChildItem -Path 'Cert:\CurrentUser\My', 'Cert:\LocalMachine\My' -CodeSigningCert -ErrorAction SilentlyContinue |
            Where-Object { $_.Thumbprint -eq $Thumbprint.Replace(' ', '') } |
            Select-Object -First 1

    if (-not $cert) { throw "No code-signing certificate with thumbprint $Thumbprint was found." }

    $sig = Set-AuthenticodeSignature -FilePath $built -Certificate $cert `
                                     -TimestampServer $TimestampServer -HashAlgorithm SHA256
    if ($sig.Status -ne 'Valid') { throw "Signing failed: $($sig.Status) - $($sig.StatusMessage)" }
}

# Replacing the file the user is running is the one failure worth explaining:
# Windows locks a running .exe, and the copy error alone does not say why.
try {
    Copy-Item -LiteralPath $built -Destination $target -Force -ErrorAction Stop
} catch {
    throw "Could not write $target - close DSOptLauncher.exe if it is running. ($($_.Exception.Message))"
}

$size   = '{0:N1} MB' -f ((Get-Item -LiteralPath $target).Length / 1MB)
$kind   = if ($aot) { 'native' } else { 'single file' }
$signed = if ($Thumbprint) { 'signed' } else { 'unsigned' }

Write-Host ''
Write-Host "  Done: $target ($size, $kind, $signed)" -ForegroundColor Green
Write-Host ''
