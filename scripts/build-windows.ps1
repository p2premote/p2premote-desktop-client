param(
    [Alias('v')][string]$Version,
    [string]$Flutter = $env:FLUTTER,
    [ValidateSet('windows-x64', 'windows-win7-x64')][string]$PackageTarget = 'windows-x64',
    [switch]$DebugBuild,
    [switch]$SkipBuild,
    [switch]$BundleDesktopEngine,
    [string]$RustDeskTinyInstaller = $env:RUSTDESK_TINY_INSTALLER
)
$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw 'Usage: .\build-windows.ps1 -v 1.15.0'
}
$root = Split-Path -Parent $PSScriptRoot
$client = Join-Path $root 'flutter_client'
$mode = if ($DebugBuild) { 'debug' } else { 'release' }
$bundle = Join-Path $client "build\windows\x64\runner\$mode"
if (!$SkipBuild) {
    if (!$Flutter) {
        $Flutter = Join-Path $env:LOCALAPPDATA 'p2premote-flutter-win7\flutter\bin\flutter.bat'
        if (!(Test-Path -LiteralPath $Flutter)) { $Flutter = 'flutter.bat' }
    }
    & "$client\build-windows.ps1" -Flutter $Flutter -ReleaseTarget $PackageTarget -Mode $mode -Version $Version
}
$info = (Get-Item -LiteralPath "$bundle\p2premote.exe").VersionInfo
$compiledVersion = "$($info.ProductMajorPart).$($info.ProductMinorPart).$($info.ProductBuildPart)"
if ($Version -ne $compiledVersion) {
    throw "Bundle version $compiledVersion does not match $Version. Rebuild before packaging."
}
& "$client\build-installer.ps1" -Bundle $bundle -ReleaseTarget $PackageTarget -Version $Version -BundleDesktopEngine:$BundleDesktopEngine -EngineInstaller $RustDeskTinyInstaller
$destination = Join-Path $root "artifacts\$PackageTarget"
New-Item -ItemType Directory -Force -Path $destination | Out-Null
$installer = Join-Path $client "build\p2premote-$Version-$PackageTarget-setup.exe"
$arch = if ($PackageTarget -eq 'windows-x64') { 'x64' } else { $PackageTarget }
Copy-Item -LiteralPath $installer -Destination "$destination\p2pRemote_$($Version)_$arch-setup.exe" -Force -PassThru
