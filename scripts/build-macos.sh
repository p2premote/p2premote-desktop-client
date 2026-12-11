#!/usr/bin/env bash
set -euo pipefail

export LANG=${LANG:-en_US.UTF-8}
export LC_ALL=${LC_ALL:-en_US.UTF-8}

usage() {
  echo "Usage: scripts/build-macos.sh -v <version> [--flutter] [--no-sccache] [--unsigned]"
}

version=""
use_sccache=1
unsigned=0
flutter_client=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -v)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      version="$2"
      shift 2
      ;;
    --no-sccache) use_sccache=0; shift ;;
    --unsigned) unsigned=1; shift ;;
    --flutter) flutter_client=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "macOS packages must be built on a macOS host." >&2
  exit 1
fi
if [[ -z "$version" ]]; then
  usage >&2
  exit 2
fi
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
  echo "version must be valid SemVer, for example 1.11.2 or 1.11.2-ebff2c" >&2
  exit 2
fi

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "$flutter_client" == 1 ]]; then
  command -v "${FLUTTER:-flutter}" >/dev/null || { echo "Set FLUTTER to the Flutter SDK executable." >&2; exit 1; }
  xcodebuild -version >/dev/null 2>&1 || {
    echo "Flutter macOS builds require full Xcode. Install Xcode and select its developer directory with xcode-select." >&2
    exit 1
  }
fi
cargo_target_dir="$repo_dir/target/macos-universal"
dist_dir="$repo_dir/artifacts/macos-universal"
export CARGO_TARGET_DIR="$cargo_target_dir"
# Punch/Exchange 与 Windows/Linux 一致由 p2premote-punch-rs 源码集成；
# Go 侧只构建 p2premote-wg-ffi（wgonly）的 userspace WireGuard 数据面 dylib，
# 与 Windows 的 p2premote-wg.dll 同源同参数（GOTOOLCHAIN 钉版仅 Windows 的
# Win7 兼容需要，macOS 用本机 Go >= 1.20 即可）。
wg_ffi_dir="${P2PREMOTE_WG_FFI_DIR:-$(cd "$repo_dir/../p2premote-wg-ffi" && pwd)}"
resources_dir="$repo_dir/src-tauri/resources"
# RustDeskTiny 使用预编译产物（与 Windows 的 RustDeskTiny-install.exe、Linux 的
# RustDeskTiny.deb 同一模式）：两个单架构 zip 来自 RustDeskTiny GitHub Release
# （p2premote/rustdeskTiny，CI 用 ditto 归档），本地缺失时按
# scripts/rustdesktiny-artifacts.env 钉版自动下载；脚本解包后 lipo 合成 universal
# app，不再依赖源码全量编译（无需 remoteDesk 检出、Xcode/Flutter/vcpkg 工具链）。
# RUSTDESK_TINY_APP 可直接指向已合成的 universal RustDeskTiny.app 复用。
tiny_app="${RUSTDESK_TINY_APP:-}"
tiny_zip_x64="$resources_dir/RustDeskTiny-macos-x86_64.zip"
tiny_zip_arm64="$resources_dir/RustDeskTiny-macos-aarch64.zip"
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/p2premote-macos.XXXXXX")"
# 与 Windows/Linux 一致：三段式版本自动追加 6 位提交后缀，service/cli 上报、
# GUI 应用内版本、pkg 文件名与 pkgbuild --version 全部统一用该值；传入值本身
# 带后缀（如 1.11.2-ebff2c）视为手动盖章，原样使用
git_commit="$(git -C "$repo_dir" rev-parse --short=6 HEAD)"
if [[ ! "$git_commit" =~ ^[0-9a-f]{6}$ ]]; then
  echo "Failed to resolve the current git commit id" >&2
  exit 1
fi
if [[ "$flutter_client" == 1 ]]; then
  build_version="$version"
  flutter_version="$(awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$repo_dir/flutter_client/pubspec.yaml")"
  [[ "$version" == "$flutter_version" ]] || { echo "Flutter version must match pubspec.yaml ($flutter_version)" >&2; exit 1; }
elif [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  build_version="$version-$git_commit"
else
  build_version="$version"
fi
# src-tauri/Cargo.toml 临时盖章（与 build-windows.ps1 的 Set-ClientVersion 同款
# 机制）：GUI 应用内版本 env!("CARGO_PKG_VERSION") 与产物文件名同源，避免
# "包文件名是新版本、软件内仍是旧版本"；构建结束由 trap 还原，Cargo.lock 随
# cargo 命令连带更新，一并备份还原
if [[ "$(grep -c '^version = "' "$repo_dir/src-tauri/Cargo.toml" || true)" -ne 1 ]]; then
  echo "expected exactly one top-level version field in src-tauri/Cargo.toml" >&2
  exit 1
fi
cp "$repo_dir/src-tauri/Cargo.toml" "$build_dir/Cargo.toml.orig"
cp "$repo_dir/Cargo.lock" "$build_dir/Cargo.lock.orig"
sed -i '' "s/^version = \".*\"/version = \"$build_version\"/" "$repo_dir/src-tauri/Cargo.toml"
echo "==> Stamped src-tauri/Cargo.toml version to $build_version"
cleanup() {
  if [[ -f "$build_dir/Cargo.toml.orig" ]]; then
    cp "$build_dir/Cargo.toml.orig" "$repo_dir/src-tauri/Cargo.toml"
  fi
  if [[ -f "$build_dir/Cargo.lock.orig" ]]; then
    cp "$build_dir/Cargo.lock.orig" "$repo_dir/Cargo.lock"
  fi
  rm -rf "$build_dir"
}
trap cleanup EXIT

for command in cargo rustup go npm npx lipo install_name_tool codesign xcrun hdiutil ditto file python3; do
  command -v "$command" >/dev/null || { echo "Missing required command: $command" >&2; exit 1; }
done
if [[ "$use_sccache" == 1 ]]; then
  command -v sccache >/dev/null 2>&1 || { echo "sccache is required by default; install it or pass --no-sccache" >&2; exit 1; }
  export RUSTC_WRAPPER=sccache
  echo "==> sccache enabled (use --no-sccache to disable)"
else
  export RUSTC_WRAPPER=""
  echo "==> sccache disabled; Rust will compile locally"
fi

is_macho() {
  file -b "$1" | grep -q '^Mach-O'
}

# 以 x86_64 包为基准复制后，逐个把 arm64 包中的 Mach-O 切片 lipo 进去。
# 基准选 x86_64 是因为 Info.plist 等非二进制资源两个架构相同，而 x86_64 侧的
# LSMinimumSystemVersion 更低，老 Intel Mac 才能继续安装合并后的包。
merge_universal_app() {
  local x64_app="$1"
  local arm_app="$2"
  local out_app="$3"
  rm -rf "$out_app"
  mkdir -p "$(dirname "$out_app")"
  cp -a "$x64_app" "$out_app"

  local arm_file rel out_file merged=0
  # find 必须输出绝对路径：rel 的前缀剥除依赖 $arm_app 开头，且 file/lipo
  # 会在脚本 cwd 而非 arm_app 下解析相对路径（曾经导致 arm64 侧全部
  # is_macho 失败、无一切片被合并）。
  while IFS= read -r -d '' arm_file; do
    rel="${arm_file#"$arm_app"/}"
    out_file="$out_app/$rel"
    if [[ ! -f "$out_file" ]]; then
      echo "Warning: file exists only in the arm64 bundle, skipping: $rel" >&2
      continue
    fi
    if [[ "$rel" == *.plist ]] && ! cmp -s "$out_file" "$arm_file"; then
      echo "Note: $rel differs between arch bundles; keeping the x86_64 copy"
    fi
    if is_macho "$out_file" && is_macho "$arm_file"; then
      if ! lipo -create "$out_file" "$arm_file" -output "$out_file"; then
        echo "Error: lipo -create failed for $rel; both sides:" >&2
        file "$out_file" "$arm_file" >&2
        exit 1
      fi
      merged=$((merged + 1))
    fi
  done < <(find "$arm_app" -type f -print0)

  for binary in RustDeskTiny service; do
    if ! lipo "$out_app/Contents/MacOS/$binary" -verify_arch x86_64 arm64; then
      echo "Error: $binary lacks x86_64/arm64 slice after merge:" >&2
      lipo -info "$out_app/Contents/MacOS/$binary" >&2 || true
      exit 1
    fi
  done
  echo "==> Merged $merged Mach-O slices into the universal RustDeskTiny.app"
}

mkdir -p "$resources_dir"
# Flutter 版默认改为按需下载 RustDeskTiny（不随主包分发，减小 ~60MB 体积并省去双架构合并与嵌套签名）；
# 若显式传入 --tiny-app 或非 Flutter（主线 WebView）构建，仍保留内置打包。
bundle_rustdesk_tiny=1
if [[ "$flutter_client" == 1 && -z "$tiny_app" ]]; then
  bundle_rustdesk_tiny=0
fi
if [[ "$bundle_rustdesk_tiny" == 1 ]]; then
  if [[ -z "$tiny_app" ]]; then
    # 产物不进 git：本地已有直接复用，缺失时（CI 等干净环境）按钉版自动下载并校验
    "$repo_dir/scripts/fetch-rustdesktiny-artifact.sh" macos-x86_64
    "$repo_dir/scripts/fetch-rustdesktiny-artifact.sh" macos-aarch64
    echo "==> Merging RustDeskTiny prebuilt archives into a universal app"
    ditto -x -k "$tiny_zip_x64" "$build_dir/tiny-x86_64"
    ditto -x -k "$tiny_zip_arm64" "$build_dir/tiny-arm64"
    merge_universal_app \
      "$build_dir/tiny-x86_64/RustDeskTiny.app" \
      "$build_dir/tiny-arm64/RustDeskTiny.app" \
      "$build_dir/tiny-universal/RustDeskTiny.app"
    tiny_app="$build_dir/tiny-universal/RustDeskTiny.app"
  fi
  [[ -d "$tiny_app" ]] || { echo "RustDeskTiny.app is missing: $tiny_app" >&2; exit 1; }
  [[ -f "$tiny_app/Contents/MacOS/RustDeskTiny" && -f "$tiny_app/Contents/MacOS/service" ]] || {
    echo "RustDeskTiny.app is incomplete (needs Contents/MacOS/RustDeskTiny and service): $tiny_app" >&2
    exit 1
  }
  rm -rf "$resources_dir/RustDeskTiny.app"
  cp -a "$tiny_app" "$resources_dir/RustDeskTiny.app"
  python3 "$repo_dir/scripts/verify-macos-app-links.py" "$tiny_app" "$resources_dir/RustDeskTiny.app"
else
  rm -rf "$resources_dir/RustDeskTiny.app"
  echo "==> Skipping bundled RustDeskTiny.app for slim Flutter macOS package (downloaded on demand)"
fi
rustup target add x86_64-apple-darwin aarch64-apple-darwin
mkdir -p "$resources_dir" "$build_dir/x86_64" "$build_dir/arm64"

build_rust_helper() {
  local triple="$1"
  local arch_dir="$2"
  local packages=(-p p2premote-service -p p2premote-cli)
  if [[ "$flutter_client" == 1 ]]; then
    packages+=(-p p2premote-flutter)
  fi
  P2PREMOTE_CLIENT_VERSION="$build_version" \
  P2PREMOTE_PUNCH_LIB_DIR="$arch_dir" cargo build \
    --manifest-path "$repo_dir/Cargo.toml" \
    --release --target "$triple" \
    "${packages[@]}"
  cp "$cargo_target_dir/$triple/release/p2premote-service" "$arch_dir/p2premote-service"
  cp "$cargo_target_dir/$triple/release/p2premote-cli" "$arch_dir/p2premote-cli"
  if [[ "$flutter_client" == 1 ]]; then
    cp "$cargo_target_dir/$triple/release/libp2premote_flutter.dylib" "$arch_dir/libp2premote_flutter.dylib"
  fi
}

build_wg() {
  local goarch="$1"
  local clang_arch="$2"
  local output="$3"
  (
    cd "$wg_ffi_dir"
    CGO_ENABLED=1 GOOS=darwin GOARCH="$goarch" CC="clang -arch $clang_arch" \
      go build -tags wgonly -mod=mod \
      -buildmode=c-shared -ldflags "-s -w" -o "$output" ./punchffi
  )
  install_name_tool -id "@rpath/libp2premote-wg.dylib" "$output"
  rm -f "${output%.dylib}.h"
}

build_wg amd64 x86_64 "$build_dir/x86_64/libp2premote-wg.dylib"
build_wg arm64 arm64 "$build_dir/arm64/libp2premote-wg.dylib"
build_rust_helper x86_64-apple-darwin "$build_dir/x86_64"
build_rust_helper aarch64-apple-darwin "$build_dir/arm64"

for artifact in p2premote-service p2premote-cli libp2premote-wg.dylib; do
  lipo -create \
    "$build_dir/x86_64/$artifact" \
    "$build_dir/arm64/$artifact" \
    -output "$resources_dir/$artifact"
  lipo "$resources_dir/$artifact" -verify_arch x86_64 arm64
done

if [[ "$unsigned" == 0 && -n "${APPLE_SIGNING_IDENTITY:-}" ]]; then
  if [[ "$bundle_rustdesk_tiny" == 1 ]]; then
    codesign --force --deep --timestamp --options runtime \
      --sign "$APPLE_SIGNING_IDENTITY" "$resources_dir/RustDeskTiny.app"
  fi
  codesign --force --timestamp --options runtime \
    --sign "$APPLE_SIGNING_IDENTITY" "$resources_dir/libp2premote-wg.dylib"
  codesign --force --timestamp --options runtime \
    --sign "$APPLE_SIGNING_IDENTITY" "$resources_dir/p2premote-service"
  codesign --force --timestamp --options runtime \
    --sign "$APPLE_SIGNING_IDENTITY" "$resources_dir/p2premote-cli"
elif [[ "$unsigned" == 1 ]]; then
  if [[ "$bundle_rustdesk_tiny" == 1 ]]; then
    codesign --force --deep --sign - "$resources_dir/RustDeskTiny.app"
  fi
elif [[ "$unsigned" == 0 ]]; then
  echo "APPLE_SIGNING_IDENTITY is required for a distributable Developer ID build." >&2
  exit 1
fi

if [[ "$flutter_client" != 1 ]]; then
  (cd "$repo_dir" && npm ci && npm run build)
fi
node "$repo_dir/scripts/build-flutter-web.mjs"
if [[ "$flutter_client" == 1 ]]; then
  (
    cd "$repo_dir/flutter_client"
    "${FLUTTER:-flutter}" build macos --release
  )
  app_path="$repo_dir/flutter_client/build/macos/Build/Products/Release/p2pRemote.app"
  [[ -d "$app_path" ]] || { echo "Flutter app bundle was not produced" >&2; exit 1; }
  bundle_resources="$app_path/Contents/Resources/resources"
  mkdir -p "$bundle_resources"
  for artifact in p2premote-service p2premote-cli libp2premote-wg.dylib .p2premote_default.json; do
    cp "$resources_dir/$artifact" "$bundle_resources/"
  done
  rm -rf "$bundle_resources/web"
  mkdir -p "$bundle_resources/web"
  cp -a "$resources_dir/web/." "$bundle_resources/web/"
  [[ -f "$bundle_resources/web/index.html" && -f "$bundle_resources/web/main.dart.js" ]] || {
    echo "Bundled Flutter Web fallback assets are incomplete in $bundle_resources/web" >&2
    exit 1
  }
  lipo -create "$build_dir/x86_64/libp2premote_flutter.dylib" \
    "$build_dir/arm64/libp2premote_flutter.dylib" \
    -output "$app_path/Contents/MacOS/libp2premote_flutter.dylib"
  lipo "$app_path/Contents/MacOS/libp2premote_flutter.dylib" -verify_arch x86_64 arm64
else
macos_config="$build_dir/tauri.macos.conf.json"
{
  printf '{\n  "package": { "version": "%s" },\n' "$build_version"
  tail -n +2 "$repo_dir/src-tauri/tauri.macos.conf.json"
} > "$macos_config"
(
  cd "$repo_dir"
  # Sign/notarize only after the nested app has been copied into the bundle.
  env -u APPLE_SIGNING_IDENTITY \
    P2PREMOTE_CLIENT_VERSION="$build_version" \
    P2PREMOTE_PREBUILT_RESOURCES=1 \
    npx tauri build --target universal-apple-darwin --bundles app --config "$macos_config"
)

app_path="$(find "$cargo_target_dir/universal-apple-darwin/release/bundle/macos" -maxdepth 1 -name '*.app' -print -quit)"
fi
[[ -n "$app_path" ]] || { echo "Universal app bundle was not produced." >&2; exit 1; }
# Tauri v1 resource copying dereferences framework links. Copy the whole nested
# app with ditto instead, before the final signature seals the outer app.
bundled_tiny_app="$app_path/Contents/Resources/resources/RustDeskTiny.app"
rm -rf "$bundled_tiny_app"
if [[ "$bundle_rustdesk_tiny" == 1 ]]; then
  ditto "$resources_dir/RustDeskTiny.app" "$bundled_tiny_app"
  python3 "$repo_dir/scripts/verify-macos-app-links.py" "$resources_dir/RustDeskTiny.app" "$bundled_tiny_app"
fi
if [[ "$unsigned" == 1 ]]; then
  codesign --force --deep \
    --entitlements "$repo_dir/src-tauri/Entitlements.plist" \
    --sign - "$app_path"
else
  codesign --force --deep --timestamp --options runtime \
    --entitlements "$repo_dir/src-tauri/Entitlements.plist" \
    --sign "$APPLE_SIGNING_IDENTITY" "$app_path"
fi
lipo "$app_path/Contents/MacOS/p2pRemote" -verify_arch x86_64 arm64
# 防回归：GUI 主程序与内嵌 service 必须报告本次构建版本。版本串可能被
# 优化器拆进指令立即数（字节扫描不可靠），改为运行 --version 取真实值；
# 历史上 tag 触发的构建曾因 Cargo.toml 未盖章出现"文件名 1.13.x、软件内
# 1.12.4-fb23c3"
if [[ "$flutter_client" == 1 ]]; then
  /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist" | grep -qxF "$build_version"
else
"$app_path/Contents/MacOS/p2pRemote" --version | grep -qF "$build_version" || {
  echo "GUI binary does not report build version $build_version" >&2
  exit 1
}
fi
"$app_path/Contents/Resources/resources/p2premote-service" --version | grep -qF "$build_version" || {
  echo "service binary does not report build version $build_version" >&2
  exit 1
}
for artifact in p2premote-service p2premote-cli libp2premote-wg.dylib; do
  lipo "$app_path/Contents/Resources/resources/$artifact" -verify_arch x86_64 arm64
done
if [[ "$bundle_rustdesk_tiny" == 1 ]]; then
  lipo "$app_path/Contents/Resources/resources/RustDeskTiny.app/Contents/MacOS/RustDeskTiny" \
    -verify_arch x86_64 arm64
  codesign --verify --deep --strict --verbose=2 "$bundled_tiny_app"
fi
codesign --verify --deep --strict --verbose=2 "$app_path"

mkdir -p "$dist_dir"

if [[ "$unsigned" == 1 ]]; then
  echo "Unsigned test build requested; skipping Apple notarization and Gatekeeper assessment."
else
  # notarytool 不收裸 .app bundle，须以 zip 提交；公证通过后 staple 回 app 本体。
  notary_zip="$build_dir/p2pRemote_notary.zip"
  ditto -c -k --keepParent "$app_path" "$notary_zip"
  if [[ -n "${APPLE_NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
    xcrun notarytool submit "$notary_zip" \
      --keychain-profile "$APPLE_NOTARY_KEYCHAIN_PROFILE" --wait
  else
    : "${APPLE_ID:?Set APPLE_NOTARY_KEYCHAIN_PROFILE or APPLE_ID}"
    : "${APPLE_TEAM_ID:?Set APPLE_TEAM_ID for notarization}"
    : "${APPLE_APP_PASSWORD:?Set APPLE_APP_PASSWORD for notarization}"
    xcrun notarytool submit "$notary_zip" \
      --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
      --password "$APPLE_APP_PASSWORD" --wait
  fi
  xcrun stapler staple "$app_path"
  xcrun stapler validate "$app_path"
  spctl --assess --type execute -v "$app_path"
fi

# ---- pkg 安装包（唯一分发格式：app + LaunchDaemon，postinstall 以 root 完成
# machine 目录/服务安装并启动） ----
# 执行位兜底：Windows 检出的工作树可能丢失脚本的 +x，pkgbuild 原样打包会让
# 安装器无法执行脚本（PKInstallErrorDomain 112）。
chmod +x "$repo_dir/scripts/macos-pkg/postinstall" "$repo_dir/scripts/macos-pkg/preinstall"
pkg_staging="$build_dir/pkg-root"
rm -rf "$pkg_staging"
mkdir -p "$pkg_staging/Applications" "$pkg_staging/Library/LaunchDaemons"
ditto "$app_path" "$pkg_staging/Applications/$(basename "$app_path")"
if [[ "$bundle_rustdesk_tiny" == 1 ]]; then
  python3 "$repo_dir/scripts/verify-macos-app-links.py" "$bundled_tiny_app" \
    "$pkg_staging/Applications/$(basename "$app_path")/Contents/Resources/resources/RustDeskTiny.app"
fi
cp "$repo_dir/src-tauri/macos/top.p2premote.service.plist" \
  "$pkg_staging/Library/LaunchDaemons/top.p2premote.service.plist"
pkg_path="$dist_dir/p2pRemote_${build_version}_macos-universal.pkg"
if [[ "$flutter_client" == 1 ]]; then
  pkg_path="$repo_dir/flutter_client/build/p2premote-${build_version}-macos-universal.pkg"
fi
rm -f "$pkg_path"
pkgbuild \
  --root "$pkg_staging" \
  --identifier top.p2premote.client \
  --version "$build_version" \
  --scripts "$repo_dir/scripts/macos-pkg" \
  --component-plist "$repo_dir/src-tauri/macos/component.plist" \
  "$pkg_path"

echo "Created $pkg_path"
