<#
.SYNOPSIS
    桌面客户端变异测试统一入口（Rust cargo-mutants + Dart 轻量级变异测试）。

.DESCRIPTION
    用于验证测试用例是否真正能拦截逻辑退化，而不是流于形式的“走过场测试”。
    由于 core/Cargo.toml 依赖相邻目录 ../../p2premote-punch-rs，Rust 侧统一采用
    cargo-mutants --in-place 并配合脏工作区检查，确保执行后源码完整还原。

.EXAMPLE
    # PR/提交前快速模式：仅变异相对 HEAD~1 的改动行（Rust + Dart）
    .\scripts\run-mutation-tests.ps1 -Mode diff -BaseRef HEAD~1

.EXAMPLE
    # 针对单个关键 Rust 文件运行变异测试并过滤特定函数
    .\scripts\run-mutation-tests.ps1 -Mode rust -File core/src/published_services.rs -Filter 'compute_adjusted'

.EXAMPLE
    # 仅预览本次将生成的变异体，不执行编译和测试
    .\scripts\run-mutation-tests.ps1 -Mode critical -ListOnly
#>
param(
    [ValidateSet('diff', 'rust', 'dart', 'critical', 'all')]
    [string]$Mode = 'diff',
    [string]$BaseRef = 'HEAD~1',
    [string]$File,
    [string]$Filter,
    [string]$Flutter,
    [int]$TimeoutSeconds = 60,
    [switch]$ListOnly,
    [switch]$AllowDirty
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))

$criticalRustTargets = @(
    @{ Package = 'p2premote-core'; File = 'core/src/service_access.rs'; TestFilter = 'service_access' },
    @{ Package = 'p2premote-core'; File = 'core/src/firewall_blocks.rs'; TestFilter = 'firewall_blocks' },
    @{ Package = 'p2premote-core'; File = 'core/src/published_services.rs'; TestFilter = 'published_services' },
    @{ Package = 'p2premote-core'; File = 'core/src/auto_keep.rs'; TestFilter = 'auto_keep' },
    @{ Package = 'p2premote-core'; File = 'core/src/traversal_policy.rs'; TestFilter = 'traversal' },
    @{ Package = 'p2premote-flutter'; File = 'flutter_client/native/desktop/src/external_tools.rs'; TestFilter = 'external_tools' }
)

function Resolve-FlutterExecutable([string]$Explicit) {
    if ($Explicit) { return $Explicit }
    $cmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $fallback = Join-Path $env:LOCALAPPDATA 'p2premote-flutter-win7\flutter\bin\flutter.bat'
    if (Test-Path -LiteralPath $fallback -PathType Leaf) { return $fallback }
    throw "未找到 flutter 可执行文件，请通过 -Flutter 参数指定。"
}

function Assert-CleanWorktreeIfNeeded() {
    if ($ListOnly -or $AllowDirty) { return }
    $dirty = & git -C $root status --porcelain
    if ($LASTEXITCODE -ne 0) { throw "git status 执行失败" }
    if ($dirty) {
        throw "工作区存在未提交改动。就地变异测试（--in-place）会临时改写源码，请先提交/暂存，或显式传入 -AllowDirty。"
    }
}

function Assert-CargoMutantsInstalled() {
    & cargo mutants --version | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "未安装 cargo-mutants。请运行: cargo install --locked cargo-mutants（或从 sourcefrog/cargo-mutants Release 下载预编译二进制到 ~/.cargo/bin）。"
    }
}

function Invoke-RustMutants([string[]]$CargoMutantsArgs, [string[]]$CargoTestArgs) {
    $allArgs = @('mutants', '--in-place')
    if ($ListOnly) { $allArgs += '--list' }
    $allArgs += $CargoMutantsArgs
    if ($Filter) { $allArgs += @('--re', $Filter) }
    if (-not $ListOnly -and $CargoTestArgs -and $CargoTestArgs.Count -gt 0) {
        $allArgs += '--'
        $allArgs += $CargoTestArgs
    }
    Write-Host ">>> cargo $($allArgs -join ' ')" -ForegroundColor Cyan
    & cargo @allArgs
    return $LASTEXITCODE
}

Push-Location $root
$tempDiff = $null
$exitCode = 0
try {
    Assert-CleanWorktreeIfNeeded

    if ($Mode -eq 'diff') {
        $tempDiff = [IO.Path]::GetTempFileName()
        $diffText = & git -C $root diff --unified=0 $BaseRef HEAD
        if ($LASTEXITCODE -ne 0) { throw "无法生成 git diff ($BaseRef..HEAD)" }
        [IO.File]::WriteAllText($tempDiff, ($diffText -join "`n"), (New-Object Text.UTF8Encoding($false)))

        Assert-CargoMutantsInstalled
        $rcRust = Invoke-RustMutants @('-p', 'p2premote-core', '-p', 'p2premote-flutter', '--in-diff', $tempDiff) @('--lib')
        if ($rcRust -ne 0) { $exitCode = $rcRust }

        $flutterExe = Resolve-FlutterExecutable $Flutter
        $dartArgs = @('scripts/mutation/dart_mutants.py', '--repo-root', $root, '--flutter', $flutterExe, '--in-diff', $tempDiff, '--timeout', [string]$TimeoutSeconds)
        if ($ListOnly) { $dartArgs += '--list' }
        if ($AllowDirty) { $dartArgs += '--allow-dirty' }
        if ($Filter) { $dartArgs += @('--filter', $Filter) }
        Write-Host ">>> python $($dartArgs -join ' ')" -ForegroundColor Cyan
        & python @dartArgs
        if ($LASTEXITCODE -ne 0 -and $exitCode -eq 0) { $exitCode = $LASTEXITCODE }
    }
    elseif ($Mode -eq 'rust') {
        Assert-CargoMutantsInstalled
        if ($File) {
            $norm = $File.Replace('\', '/')
            $pkg = if ($norm.StartsWith('flutter_client/native/desktop/')) { 'p2premote-flutter' } else { 'p2premote-core' }
            $exitCode = Invoke-RustMutants @('-p', $pkg, '-f', $norm) @('--lib')
        } else {
            foreach ($t in $criticalRustTargets) {
                $rc = Invoke-RustMutants @('-p', $t.Package, '-f', $t.File) @('--lib', $t.TestFilter)
                if ($rc -ne 0) { $exitCode = $rc }
            }
        }
    }
    elseif ($Mode -eq 'dart') {
        $flutterExe = Resolve-FlutterExecutable $Flutter
        $dartArgs = @('scripts/mutation/dart_mutants.py', '--repo-root', $root, '--flutter', $flutterExe, '--timeout', [string]$TimeoutSeconds)
        if ($File) { $dartArgs += @('--file', $File) }
        if ($ListOnly) { $dartArgs += '--list' }
        if ($AllowDirty) { $dartArgs += '--allow-dirty' }
        if ($Filter) { $dartArgs += @('--filter', $Filter) }
        Write-Host ">>> python $($dartArgs -join ' ')" -ForegroundColor Cyan
        & python @dartArgs
        $exitCode = $LASTEXITCODE
    }
    elseif ($Mode -eq 'critical' -or $Mode -eq 'all') {
        Assert-CargoMutantsInstalled
        foreach ($t in $criticalRustTargets) {
            $rc = Invoke-RustMutants @('-p', $t.Package, '-f', $t.File) @('--lib', $t.TestFilter)
            if ($rc -ne 0) { $exitCode = $rc }
        }
        $flutterExe = Resolve-FlutterExecutable $Flutter
        $dartArgs = @('scripts/mutation/dart_mutants.py', '--repo-root', $root, '--flutter', $flutterExe, '--timeout', [string]$TimeoutSeconds)
        if ($ListOnly) { $dartArgs += '--list' }
        if ($AllowDirty) { $dartArgs += '--allow-dirty' }
        if ($Filter) { $dartArgs += @('--filter', $Filter) }
        Write-Host ">>> python $($dartArgs -join ' ')" -ForegroundColor Cyan
        & python @dartArgs
        if ($LASTEXITCODE -ne 0 -and $exitCode -eq 0) { $exitCode = $LASTEXITCODE }
    }
} finally {
    if ($tempDiff -and (Test-Path -LiteralPath $tempDiff)) {
        Remove-Item -LiteralPath $tempDiff -Force -ErrorAction SilentlyContinue
    }
    Pop-Location
}

exit $exitCode
