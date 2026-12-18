param(
    [string]$Version,
    [string]$Bundle,
    [string]$EngineInstaller,
    [ValidateSet('windows-x64', 'windows-win7-x64')][string]$ReleaseTarget,
    [switch]$BundleDesktopEngine,
    [string]$NsisPath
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
        $EngineInstaller = Join-Path $repository "resources\$engineName"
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
if (!$Version) { $Version = ($versionLine -replace '^version:\s*', '').Split('+')[0] }
$output = Join-Path $project "build\p2premote-$version-$ReleaseTarget-setup.exe"
$Bundle = (Resolve-Path -LiteralPath $Bundle).Path
$generated = Join-Path $project 'build\installer'
New-Item -ItemType Directory -Path $generated -Force | Out-Null

function ConvertTo-NsisLiteral([string] $value) {
    $value.Replace('$', '$$').Replace('"', '$\"')
}

$mainBinary = Join-Path $Bundle 'p2premote.exe'
$payload = [Collections.Generic.List[object]]::new()
if ($EngineInstaller) {
    $enginePayload = Join-Path $generated 'RustDeskTiny-install.exe'
    Copy-Item -LiteralPath $EngineInstaller -Destination $enginePayload -Force
    $payload.Add([pscustomobject]@{ Source = $enginePayload; Target = 'resources\RustDeskTiny-install.exe' })
}
Get-ChildItem -LiteralPath $Bundle -File -Recurse | Where-Object {
    $_.FullName -ne $mainBinary -and $_.Extension -ne '.pdb' -and $_.Name -ne '.gitignore'
} | ForEach-Object {
    $payload.Add([pscustomobject]@{ Source = $_.FullName; Target = $_.FullName.Substring($Bundle.Length + 1) })
}

$directories = @($payload | ForEach-Object {
    $parent = Split-Path -Parent $_.Target
    while ($parent) { $parent; $parent = Split-Path -Parent $parent }
} | Sort-Object -Unique)
$byDepth = { [int]($_ -split '\\').Count }

$install = [Collections.Generic.List[string]]::new()
$uninstall = [Collections.Generic.List[string]]::new()
foreach ($directory in ($directories | Sort-Object $byDepth)) {
    $install.Add("  CreateDirectory `"`$INSTDIR\$(ConvertTo-NsisLiteral $directory)`"")
}
foreach ($entry in $payload) {
    $install.Add("  File `"/oname=$(ConvertTo-NsisLiteral $entry.Target)`" `"$(ConvertTo-NsisLiteral $entry.Source)`"")
    $uninstall.Add("  Delete `"`$INSTDIR\$(ConvertTo-NsisLiteral $entry.Target)`"")
}
# installer.nsi removes resources\web recursively at uninstall time, so that
# tree is left out of the generated directory list.
$uninstallDirectories = @($directories | Where-Object { $_ -ne 'resources\web' -and -not $_.StartsWith('resources\web\') })
foreach ($directory in ($uninstallDirectories | Sort-Object $byDepth -Descending)) {
    $uninstall.Add("  RMDir /REBOOTOK `"`$INSTDIR\$(ConvertTo-NsisLiteral $directory)`"")
}
$utf8Bom = [Text.UTF8Encoding]::new($true)
[IO.File]::WriteAllLines((Join-Path $generated 'install-files.nsh'), $install, $utf8Bom)
[IO.File]::WriteAllLines((Join-Path $generated 'uninstall-files.nsh'), $uninstall, $utf8Bom)
$estimatedSize = [int](($payload | ForEach-Object { (Get-Item -LiteralPath $_.Source).Length } | Measure-Object -Sum).Sum / 1KB)

$makensis = $null
foreach ($candidate in @(
    $NsisPath,
    (Get-Command makensis.exe -ErrorAction SilentlyContinue).Source,
    $(if ($env:NSISDIR) { Join-Path $env:NSISDIR 'makensis.exe' }),
    $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Programs\NSIS\makensis.exe' }),
    $(if (${env:ProgramFiles(x86)}) { Join-Path ${env:ProgramFiles(x86)} 'NSIS\makensis.exe' }),
    $(if ($env:ProgramFiles) { Join-Path $env:ProgramFiles 'NSIS\makensis.exe' })
)) {
    if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        $makensis = (Resolve-Path -LiteralPath $candidate).Path
        break
    }
}
if (!$makensis) { throw 'makensis.exe was not found. Install NSIS 3 and add it to PATH, or pass -NsisPath.' }
$nsisVersion = (& $makensis -VERSION) -join ''
if ($nsisVersion -notmatch '^v3\.') { throw "NSIS 3 is required, found $nsisVersion at $makensis" }

# makensis starts in the script directory, which resolves the includes next to it.
& $makensis /V2 `
    "/DVERSION=$version" `
    "/DVERSIONWITHBUILD=$version.0" `
    "/DMAINBINARYSRCPATH=$mainBinary" `
    "/DOUTFILE=$output" `
    "/DINSTALLERICON=$(Join-Path $repository 'resources\icons\icon.ico')" `
    "/DESTIMATEDSIZE=$estimatedSize" `
    "/DGENERATED=$generated" `
    (Join-Path $project 'packaging\windows\installer.nsi')
if ($LASTEXITCODE -ne 0) { throw 'NSIS packaging failed' }
if (!(Test-Path -LiteralPath $output -PathType Leaf)) { throw "NSIS did not produce $output" }
Write-Output $output
