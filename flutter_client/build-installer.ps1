param(
    [string]$Makensis,
    [string]$Bundle,
    [string]$EngineInstaller,
    [ValidateSet('windows-x64', 'windows-win7-x64')][string]$ReleaseTarget
)
$ErrorActionPreference = 'Stop'
$project = $PSScriptRoot
$repository = Split-Path -Parent $project
if (!$Bundle) { $Bundle = Join-Path $project 'build\windows\x64\runner\Release' }
$targetFile = Join-Path $Bundle 'resources\.release-target'
if (!(Test-Path -LiteralPath $targetFile)) { throw 'Build the Windows bundle first. Missing release target metadata.' }
$bundleTarget = [IO.File]::ReadAllText($targetFile).Trim()
if ($bundleTarget -notin @('windows-x64', 'windows-win7-x64')) { throw 'Unsupported bundle release target' }
if ($ReleaseTarget -and $ReleaseTarget -ne $bundleTarget) { throw 'The installer release target must match the compiled Windows bundle.' }
$ReleaseTarget = $bundleTarget
if (!$Makensis) {
    $command = Get-Command makensis -ErrorAction SilentlyContinue
    $Makensis = if ($command) { $command.Source } else { Join-Path $env:LOCALAPPDATA 'tauri\NSIS\makensis.exe' }
}
if (!$EngineInstaller) {
    $engineName = if ($ReleaseTarget -eq 'windows-win7-x64') { 'RustDeskTinyLegacy-install.exe' } else { 'RustDeskTiny-install.exe' }
    $EngineInstaller = Join-Path $repository "src-tauri\resources\$engineName"
    if (!(Test-Path -LiteralPath $EngineInstaller)) {
        & (Join-Path $repository 'scripts\fetch-rustdesktiny-artifact.ps1') -Kind $ReleaseTarget
    }
}
foreach ($name in @('p2premote.exe', 'resources\p2premote-service.exe', 'resources\p2premote-cli.exe', 'resources\p2premote-wg.dll', 'resources\wintun.dll', 'resources\web\index.html', 'p2premote_flutter.dll', 'p2premote-wg.dll', 'wintun.dll', 'msvcp140.dll', 'vcruntime140.dll')) {
    if (!(Test-Path -LiteralPath (Join-Path $Bundle $name))) { throw "Build the Windows bundle first. Missing $name" }
}
if (Test-Path -LiteralPath (Join-Path $Bundle 'p2premote-service.exe')) {
    throw 'Keep the service in resources so the GUI and service use the same machine data directory.'
}
$versionLine = [IO.File]::ReadAllLines((Join-Path $project 'pubspec.yaml')) | Where-Object { $_.StartsWith('version:') }
$version = ($versionLine -replace '^version:\s*', '').Split('+')[0]
$output = Join-Path $project "build\p2premote-$version-$ReleaseTarget-setup.exe"
$replacedEngine = if ($ReleaseTarget -eq 'windows-win7-x64') { 'RustDeskTiny' } else { 'RustDeskTinyLegacy' }
& $Makensis "/DVERSION=$version" "/DBUNDLE=$Bundle" "/DOUTPUT=$output" "/DENGINE_INSTALLER=$EngineInstaller" "/DREPLACED_ENGINE=$replacedEngine" (Join-Path $project 'packaging\windows.nsi')
if ($LASTEXITCODE -ne 0) { throw 'NSIS packaging failed' }
Write-Output $output
