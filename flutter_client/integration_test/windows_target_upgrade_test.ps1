param(
    [Parameter(Mandatory = $true)][string]$NormalInstaller,
    [Parameter(Mandatory = $true)][string]$Win7Installer,
    [string]$ApplicationRoot = 'C:\Program Files\p2pRemote',
    [string]$BridgeHost = 'C:\p2premote-test\native-bridge\bridge-host.exe'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
foreach ($path in @($NormalInstaller, $Win7Installer, $BridgeHost)) {
    if (!(Test-Path -LiteralPath $path)) { throw "Missing test input: $path" }
}
$work = Join-Path ([IO.Path]::GetTempPath()) ('p2premote-target-test-' + [Guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
Copy-Item -LiteralPath $BridgeHost -Destination (Join-Path $work 'bridge-host.exe')

function Read-InstalledStatus {
    foreach ($name in @('p2premote_flutter.dll', 'p2premote-wg.dll', 'wintun.dll')) {
        Copy-Item -LiteralPath (Join-Path $ApplicationRoot $name) -Destination $work -Force
    }
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        $raw = '{"t":"Status"}' | & (Join-Path $work 'bridge-host.exe')
        try {
            $envelope = $raw | ConvertFrom-Json
            $reply = $envelope.response | ConvertFrom-Json
            if (!$envelope.error -and $reply.c.ok -and $reply.c.status) {
                return $reply.c.status
            }
        } catch { }
        Start-Sleep -Seconds 1
    }
    throw 'Installed bridge did not return service status'
}

function Install-Target([string]$Installer, [string]$Target, [string]$Engine, [string]$ReplacedEngine) {
    $process = Start-Process -FilePath $Installer -ArgumentList '/S' -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Installer failed: $Target" }
    $actualTarget = [IO.File]::ReadAllText((Join-Path $ApplicationRoot 'resources\.release-target')).Trim()
    if ($actualTarget -ne $Target) { throw "Installed target does not match $Target" }
    if (!(Test-Path -LiteralPath (Join-Path $ApplicationRoot "RustDeskTiny\$Engine.exe"))) {
        throw "Missing remote desktop executable: $Engine"
    }
    if (Test-Path -LiteralPath (Join-Path $ApplicationRoot "RustDeskTiny\$ReplacedEngine.exe")) {
        throw "Obsolete remote desktop executable remains: $ReplacedEngine"
    }
    if (Get-Service -Name $ReplacedEngine -ErrorAction SilentlyContinue) {
        throw "Obsolete remote desktop service remains: $ReplacedEngine"
    }
    if ((Get-Service -Name $Engine).Status -ne 'Running') { throw "$Engine service is not running" }
    $status = Read-InstalledStatus
    if ($status.device_id -ne $script:before.device_id -or
        $status.device_uuid -ne $script:before.device_uuid -or
        $status.logged_in -ne $script:before.logged_in) {
        throw "Account or device identity changed after installing $Target"
    }
}

try {
    $script:before = Read-InstalledStatus
    try {
        Install-Target $Win7Installer 'windows-win7-x64' 'RustDeskTinyLegacy' 'RustDeskTiny'
        Write-Output 'Win7 target: installed bridge loaded; identity retained; only Legacy remote desktop service remains'
    } finally {
        Install-Target $NormalInstaller 'windows-x64' 'RustDeskTiny' 'RustDeskTinyLegacy'
        Write-Output 'Normal target restored: installed bridge loaded; identity retained; only normal remote desktop service remains'
    }
} finally {
    $resolvedWork = (Resolve-Path -LiteralPath $work).Path
    $temporaryRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
    if ((Split-Path -Parent $resolvedWork) -ne $temporaryRoot) { throw 'Unexpected test directory location' }
    Remove-Item -LiteralPath $work -Recurse -Force
}
