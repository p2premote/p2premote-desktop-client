param(
    [string]$Flutter = 'flutter',
    [string]$AndroidSdk = $env:ANDROID_HOME,
    [string]$NdkVersion = '27.0.12077973',
    [string]$RustToolchain = '1.94.1',
    [string]$WireGuardAar,
    [string]$SigningProperties,
    [ValidateSet('debug', 'release')][string]$Mode = 'debug'
)
$ErrorActionPreference = 'Stop'
$project = $PSScriptRoot
if (!$AndroidSdk) { $AndroidSdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
$toolBin = Join-Path $AndroidSdk "ndk\$NdkVersion\toolchains\llvm\prebuilt\windows-x86_64\bin"
if (!(Test-Path -LiteralPath $toolBin)) { throw "Android NDK is missing at $toolBin" }
if (!$WireGuardAar) {
    $WireGuardAar = Join-Path (Split-Path -Parent (Split-Path -Parent $project)) 'p2premote-wg-ffi\libwgmobile.aar'
}
if (!(Test-Path -LiteralPath $WireGuardAar)) { throw 'Build libwgmobile.aar with p2premote-wg-ffi/build-android-aar.sh and pass -WireGuardAar.' }
New-Item -ItemType Directory -Path "$project\android\app\libs" -Force | Out-Null
Copy-Item -LiteralPath $WireGuardAar -Destination "$project\android\app\libs\libwgmobile.aar"
$targets = @(
    @{ Rust = 'aarch64-linux-android'; Abi = 'arm64-v8a'; Clang = 'aarch64-linux-android29' },
    @{ Rust = 'x86_64-linux-android'; Abi = 'x86_64'; Clang = 'x86_64-linux-android29' }
)
foreach ($target in $targets) {
    $key = $target.Rust.Replace('-', '_')
    Set-Item "Env:CC_$key" "$toolBin\$($target.Clang)-clang.cmd"
    Set-Item "Env:CXX_$key" "$toolBin\$($target.Clang)-clang++.cmd"
    Set-Item "Env:AR_$key" "$toolBin\llvm-ar.exe"
    Set-Item "Env:CARGO_TARGET_$($key.ToUpper())_LINKER" "$toolBin\$($target.Clang)-clang.cmd"
    & rustup target add --toolchain $RustToolchain $target.Rust
    if ($LASTEXITCODE -ne 0) { throw "Rust target installation failed for $($target.Rust)" }
    foreach ($crate in @(
        @{ Name = 'punch-native'; Library = 'p2premote_punch_jni' },
        @{ Name = 'riperf3-native'; Library = 'p2premote_riperf3_jni' }
    )) {
        & cargo "+$RustToolchain" build --manifest-path "$project\native\android\$($crate.Name)\Cargo.toml" --release --target $target.Rust --target-dir "$project\build\android-native"
        if ($LASTEXITCODE -ne 0) { throw "Native build failed for $($crate.Name) $($target.Abi)" }
        $destination = "$project\android\app\src\main\jniLibs\$($target.Abi)"
        New-Item -ItemType Directory -Path $destination -Force | Out-Null
        Copy-Item -LiteralPath "$project\build\android-native\$($target.Rust)\release\lib$($crate.Library).so" -Destination $destination
    }
}
Push-Location $project
try {
    if ($SigningProperties) {
        $env:P2PREMOTE_SIGNING_PROPERTIES = [IO.Path]::GetFullPath($SigningProperties)
    }
    & $Flutter build apk "--$Mode"
    if ($LASTEXITCODE -ne 0) { throw 'Flutter Android build failed' }
} finally { Pop-Location }
