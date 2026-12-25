param(
    [Parameter(Mandatory=$true)][string]$ConfigPath,
    [string]$Version,
    [string]$Flutter = 'flutter',
    [string]$OutputDirectory,
    [ValidateRange(1,100)][int]$Repeat = 1,
    [switch]$UseInstalledBuild
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$ConfigPath = [IO.Path]::GetFullPath($ConfigPath)
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $root 'build/windows-regression' }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
[IO.Directory]::CreateDirectory($OutputDirectory) | Out-Null
$config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
# flutter_client/pubspec.yaml is the only version source of the installer and its service.
$pubspecVersion = ([IO.File]::ReadAllLines((Join-Path $root 'flutter_client/pubspec.yaml')) |
    Where-Object { $_.StartsWith('version:') } | ForEach-Object { ($_ -replace '^\s*version:\s*', '').Split('+')[0] })
if (-not $pubspecVersion) { throw 'flutter_client/pubspec.yaml does not declare a version' }
if ($Version -and $Version -ne $pubspecVersion) { throw "Version $Version does not match flutter_client/pubspec.yaml ($pubspecVersion)" }
$Version = $pubspecVersion
Push-Location $root
try {
    & python scripts/regression/run.py --config $ConfigPath --output $OutputDirectory --validate-only
    if ($LASTEXITCODE -ne 0) { throw 'Regression configuration or credential references are invalid' }
    & python -m unittest discover -s scripts/regression -p 'test_*.py'
    if ($LASTEXITCODE -ne 0) { throw 'Regression driver unit tests failed' }
    & cargo test -p p2premote-core -p p2premote-cli -p p2premote-notifier -p p2premote-flutter
    if ($LASTEXITCODE -ne 0) { throw 'Desktop unit tests failed' }
    Push-Location (Join-Path $root 'flutter_client')
    try {
        & $Flutter test
        if ($LASTEXITCODE -ne 0) { throw 'Flutter unit tests failed' }
    } finally {
        Pop-Location
    }
    $arguments = @('scripts/regression/run.py', '--output', $OutputDirectory, '--repeat', [string]$Repeat)
    if (-not $UseInstalledBuild) {
        & (Join-Path $root 'flutter_client/build-windows.ps1') -Flutter $Flutter -ReleaseTarget windows-x64 -Mode release
        if (-not $?) { throw 'Windows package build failed' }
        & (Join-Path $root 'flutter_client/build-installer.ps1') -ReleaseTarget windows-x64
        if (-not $?) { throw 'Windows installer build failed' }
        $installer = Join-Path $root "flutter_client/build/p2premote-$Version-windows-x64-setup.exe"
        if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) { throw 'Current build installer is missing' }
        $env:P2PREMOTE_REGRESSION_BUILT_INSTALLER = $installer
        $env:P2PREMOTE_REGRESSION_BUILT_SHA256 = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
        foreach ($name in @('a','b')) {
            $peer = $config.peers.$name
            $peer | Add-Member -Force NoteProperty expected_service_version $Version
            $peer | Add-Member -Force NoteProperty installer_env 'P2PREMOTE_REGRESSION_BUILT_INSTALLER'
            $peer | Add-Member -Force NoteProperty installer_sha256_env 'P2PREMOTE_REGRESSION_BUILT_SHA256'
        }
        $arguments += '--deploy'
    }
    $manifest = @{ runner_revision=(& git rev-parse HEAD).Trim(); expected_versions=@{} }
    foreach ($dependency in @('p2premote-punch-rs', 'p2premote-wg-ffi')) {
        $dependencyPath = Join-Path (Split-Path -Parent $root) $dependency
        if (Test-Path -LiteralPath (Join-Path $dependencyPath '.git')) {
            $manifest[$dependency] = (& git -C $dependencyPath rev-parse HEAD).Trim()
            if ($LASTEXITCODE -ne 0) { throw 'Cannot record dependency revision' }
        }
    }
    foreach ($name in @('a','b')) { $manifest.expected_versions[$name] = $config.peers.$name.expected_service_version }
    if (-not $UseInstalledBuild) { $manifest.installer_sha256 = $env:P2PREMOTE_REGRESSION_BUILT_SHA256 }
    [IO.File]::WriteAllText((Join-Path $OutputDirectory 'build-manifest.json'),
        ($manifest | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
    $effectiveConfig = Join-Path $OutputDirectory 'effective-config.json'
    [IO.File]::WriteAllText($effectiveConfig, ($config | ConvertTo-Json -Depth 30), (New-Object Text.UTF8Encoding($false)))
    $arguments += @('--config', $effectiveConfig)
    & python @arguments
    if ($LASTEXITCODE -ne 0) { throw 'Windows VM regression failed; inspect results.json and junit.xml' }
} finally {
    Pop-Location
}
