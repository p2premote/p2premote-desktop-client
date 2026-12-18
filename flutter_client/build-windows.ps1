param(
    [string]$Version,
    [string]$Flutter = 'flutter',
    [string]$RustToolchain = '1.77.2',
    [string]$TargetDirectory,
    [ValidateSet('windows-x64', 'windows-win7-x64')][string]$ReleaseTarget = 'windows-x64',
    [ValidateSet('debug', 'release')][string]$Mode = 'release'
)
$ErrorActionPreference = 'Stop'
$flutterVersion = & $Flutter --version --machine | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $flutterVersion.frameworkVersion -ne '3.19.6') {
    throw 'The Windows 7 SP1 build requires Flutter 3.19.6. Pass its flutter.bat with -Flutter.'
}
if ($RustToolchain -ne '1.77.2') { throw 'The Windows 7 SP1 build requires Rust 1.77.2.' }
$project = $PSScriptRoot
$repository = Split-Path -Parent $project
if (!$TargetDirectory) { $TargetDirectory = Join-Path $project 'build\native' }
$versionLine = [IO.File]::ReadAllLines((Join-Path $project 'pubspec.yaml')) | Where-Object { $_.StartsWith('version:') }
if (!$Version) { $Version = ($versionLine -replace '^version:\s*', '').Split('+')[0] }
$env:P2PREMOTE_CLIENT_VERSION = $Version
$env:P2PREMOTE_RELEASE_TARGET = $ReleaseTarget
Push-Location $repository
try {
    $cargoArguments = @('build', '-p', 'p2premote-flutter', '-p', 'p2premote-service', '-p', 'p2premote-cli', '-p', 'p2premote-notifier', '--target-dir', $TargetDirectory)
    if ($Mode -eq 'release') { $cargoArguments += '--release' }
    & cargo "+$RustToolchain" @cargoArguments
    if ($LASTEXITCODE -ne 0) { throw 'Rust bridge build failed' }
    Push-Location $project
    try {
        & $Flutter build windows "--$Mode" "--build-name=$Version" "--dart-define=P2PREMOTE_CLIENT_VERSION=$env:P2PREMOTE_CLIENT_VERSION"
        if ($LASTEXITCODE -ne 0) { throw 'Flutter Windows build failed' }
    } finally { Pop-Location }
    $output = Join-Path $project "build\windows\x64\runner\$((Get-Culture).TextInfo.ToTitleCase($Mode))"
    foreach ($obsolete in @('p2premote_client.exe', 'p2premote_client.pdb', 'p2premote-service.exe')) {
        $obsoletePath = Join-Path $output $obsolete
        if (Test-Path -LiteralPath $obsoletePath) { Remove-Item -LiteralPath $obsoletePath }
    }
    Copy-Item -LiteralPath "$TargetDirectory\$Mode\p2premote_flutter.dll" -Destination $output
    Copy-Item -LiteralPath "$repository\resources\p2premote-wg.dll" -Destination $output
    Copy-Item -LiteralPath "$repository\resources\wintun.dll" -Destination $output
    $resources = Join-Path $output 'resources'
    New-Item -ItemType Directory -Path "$resources\web" -Force | Out-Null
    Set-Content -LiteralPath "$resources\.release-target" -Value $ReleaseTarget -Encoding ASCII
    foreach ($binary in @('p2premote-service.exe', 'p2premote-cli.exe', 'p2premote-notifier.exe')) {
        Copy-Item -LiteralPath "$TargetDirectory\$Mode\$binary" -Destination $resources
    }
    foreach ($asset in @('p2premote-wg.dll', 'wintun.dll', '.p2premote_default.json')) {
        Copy-Item -LiteralPath "$repository\resources\$asset" -Destination $resources
    }
    $env:FLUTTER = $Flutter
    & node (Join-Path $repository 'scripts\build-flutter-web.mjs')
    if ($LASTEXITCODE -ne 0) { throw 'Flutter Web management build failed' }
    Copy-Item -Path "$repository\resources\web\*" -Destination "$resources\web" -Recurse -Force
    Write-Output $output
} finally { Pop-Location }
