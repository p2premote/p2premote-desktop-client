param(
    [string]$Bundle,
    [string]$EngineInstaller,
    [ValidateSet('windows-x64', 'windows-win7-x64')][string]$ReleaseTarget,
    [switch]$BundleDesktopEngine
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
if ($BundleDesktopEngine -or $EngineInstaller) {
    if (!$EngineInstaller) {
        $engineName = if ($ReleaseTarget -eq 'windows-win7-x64') { 'RustDeskTinyLegacy-install.exe' } else { 'RustDeskTiny-install.exe' }
        $EngineInstaller = Join-Path $repository "src-tauri\resources\$engineName"
        if (!(Test-Path -LiteralPath $EngineInstaller)) {
            & (Join-Path $repository 'scripts\fetch-rustdesktiny-artifact.ps1') -Kind $ReleaseTarget
        }
    }
}
foreach ($name in @('p2premote.exe', 'resources\p2premote-service.exe', 'resources\p2premote-cli.exe', 'resources\p2premote-notifier.exe', 'resources\p2premote-wg.dll', 'resources\wintun.dll', 'resources\web\index.html', 'p2premote_flutter.dll', 'p2premote-wg.dll', 'wintun.dll', 'msvcp140.dll', 'vcruntime140.dll')) {
    if (!(Test-Path -LiteralPath (Join-Path $Bundle $name))) { throw "Build the Windows bundle first. Missing $name" }
}
if (Test-Path -LiteralPath (Join-Path $Bundle 'p2premote-service.exe')) {
    throw 'Keep the service in resources so the GUI and service use the same machine data directory.'
}
$versionLine = [IO.File]::ReadAllLines((Join-Path $project 'pubspec.yaml')) | Where-Object { $_.StartsWith('version:') }
$version = ($versionLine -replace '^version:\s*', '').Split('+')[0]
$output = Join-Path $project "build\p2premote-$version-$ReleaseTarget-setup.exe"
$Bundle = (Resolve-Path -LiteralPath $Bundle).Path
$generated = Join-Path $project 'build\installer'
New-Item -ItemType Directory -Path $generated -Force | Out-Null
$target = Join-Path $generated 'target'
New-Item -ItemType Directory -Path "$target\release" -Force | Out-Null
Copy-Item -LiteralPath "$Bundle\p2premote.exe" -Destination "$target\release\p2premote.exe" -Force
# Tauri's build runner consumes the already compiled Flutter application.
$runner = Join-Path $generated 'prebuilt.cmd'
[IO.File]::WriteAllText($runner, "@exit /b 0`r`n", [Text.Encoding]::ASCII)
$resources = @{}
Get-ChildItem -LiteralPath $Bundle -File -Recurse | Where-Object {
    $_.FullName -ne "$Bundle\p2premote.exe" -and $_.Extension -ne '.pdb'
} | ForEach-Object {
    $relative = $_.FullName.Substring($Bundle.Length + 1)
    $directory = Split-Path -Parent $relative
    $resources[$_.FullName] = if ($directory) { $directory } else { '.' }
}
if ($EngineInstaller) {
    $enginePayload = Join-Path $generated 'RustDeskTiny-install.exe'
    Copy-Item -LiteralPath $EngineInstaller -Destination $enginePayload -Force
    $resources[$enginePayload] = 'resources'
}
$config = @{
    package = @{ version = $version }
    build = @{ beforeBuildCommand = ''; distDir = '../flutter_client/build/web' }
    tauri = @{ bundle = @{
        resources = $resources
        windows = @{ nsis = @{ template = './installer-v1.nsi' }; webviewInstallMode = @{ type = 'skip' } }
    } }
}
$configPath = Join-Path $generated 'tauri.flutter.json'
[IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
$previousTarget = $env:CARGO_TARGET_DIR
$env:CARGO_TARGET_DIR = $target
Push-Location $repository
try {
    & node node_modules/@tauri-apps/cli/tauri.js build --ci --runner $runner --config $configPath --bundles nsis
    if ($LASTEXITCODE -ne 0) { throw 'Tauri NSIS packaging failed' }
    $installer = Get-ChildItem -LiteralPath "$target\release\bundle\nsis" -Filter '*setup.exe' | Select-Object -First 1
    Copy-Item -LiteralPath $installer.FullName -Destination $output -Force
} finally {
    Pop-Location
    $env:CARGO_TARGET_DIR = $previousTarget
}
Write-Output $output
