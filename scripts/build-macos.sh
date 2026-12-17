#!/usr/bin/env bash
set -euo pipefail

export LANG=${LANG:-en_US.UTF-8}
export LC_ALL=${LC_ALL:-en_US.UTF-8}

usage() {
  echo "Usage: scripts/build-macos.sh -v <version> [--no-sccache] [--unsigned]"
}

version=""
use_sccache=1
unsigned=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -v)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      version="$2"
      shift 2
      ;;
    --no-sccache) use_sccache=0; shift ;;
    --unsigned) unsigned=1; shift ;;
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

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
command -v "${FLUTTER:-flutter}" >/dev/null || { echo "Set FLUTTER to the Flutter SDK executable." >&2; exit 1; }
xcodebuild -version >/dev/null 2>&1 || {
  echo "Flutter macOS builds require full Xcode. Install Xcode and select its developer directory with xcode-select." >&2
  exit 1
}
# service/cli 上报、GUI 应用内版本、pkg 文件名与 pkgbuild --version 全部使用
# flutter_client/pubspec.yaml 中的版本，传入的 -v 必须与之一致。
flutter_version="$(awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$repo_dir/flutter_client/pubspec.yaml")"
[[ "$version" == "$flutter_version" ]] || { echo "version must match flutter_client/pubspec.yaml ($flutter_version)" >&2; exit 1; }
build_version="$version"

cargo_target_dir="$repo_dir/target/macos-universal"
export CARGO_TARGET_DIR="$cargo_target_dir"
# Punch/Exchange 与 Windows/Linux 一致由 p2premote-punch-rs 源码集成；
# Go 侧只构建 p2premote-wg-ffi（wgonly）的 userspace WireGuard 数据面 dylib，
# 与 Windows 的 p2premote-wg.dll 同源同参数（GOTOOLCHAIN 钉版仅 Windows 的
# Win7 兼容需要，macOS 用本机 Go >= 1.20 即可）。
wg_ffi_dir="${P2PREMOTE_WG_FFI_DIR:-$(cd "$repo_dir/../p2premote-wg-ffi" && pwd)}"
resources_dir="$repo_dir/resources"
tiny_app="${RUSTDESK_TINY_APP:-}"
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/p2premote-macos.XXXXXX")"
cleanup() {
  rm -rf "$build_dir"
}
trap cleanup EXIT

for command in cargo rustup go node lipo install_name_tool codesign xcrun hdiutil ditto file python3; do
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

mkdir -p "$resources_dir"
# RustDeskTiny 默认按需下载，不随主包分发（减小 ~60MB 体积并省去双架构合并与嵌套签名）。
# RUSTDESK_TINY_APP 可指向已合成的 universal RustDeskTiny.app，设置后随包内置。
bundle_rustdesk_tiny=0
if [[ -n "$tiny_app" ]]; then
  bundle_rustdesk_tiny=1
fi
if [[ "$bundle_rustdesk_tiny" == 1 ]]; then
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
  echo "==> Skipping bundled RustDeskTiny.app for slim macOS package (downloaded on demand)"
fi
rustup target add x86_64-apple-darwin aarch64-apple-darwin
mkdir -p "$resources_dir" "$build_dir/x86_64" "$build_dir/arm64"

build_rust_helper() {
  local triple="$1"
  local arch_dir="$2"
  P2PREMOTE_CLIENT_VERSION="$build_version" \
  P2PREMOTE_PUNCH_LIB_DIR="$arch_dir" cargo build \
    --manifest-path "$repo_dir/Cargo.toml" \
    --release --target "$triple" \
    -p p2premote-service -p p2premote-cli -p p2premote-flutter
  cp "$cargo_target_dir/$triple/release/p2premote-service" "$arch_dir/p2premote-service"
  cp "$cargo_target_dir/$triple/release/p2premote-cli" "$arch_dir/p2premote-cli"
  cp "$cargo_target_dir/$triple/release/libp2premote_flutter.dylib" "$arch_dir/libp2premote_flutter.dylib"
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

node "$repo_dir/scripts/build-flutter-web.mjs"
(
  cd "$repo_dir/flutter_client"
  "${FLUTTER:-flutter}" build macos --release "--dart-define=P2PREMOTE_CLIENT_VERSION=$build_version"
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
# Copy the whole nested app with ditto before the final signature seals the outer app.
bundled_tiny_app="$app_path/Contents/Resources/resources/RustDeskTiny.app"
rm -rf "$bundled_tiny_app"
if [[ "$bundle_rustdesk_tiny" == 1 ]]; then
  ditto "$resources_dir/RustDeskTiny.app" "$bundled_tiny_app"
  python3 "$repo_dir/scripts/verify-macos-app-links.py" "$resources_dir/RustDeskTiny.app" "$bundled_tiny_app"
fi
if [[ "$unsigned" == 1 ]]; then
  codesign --force --deep \
    --entitlements "$repo_dir/packaging/macos/Entitlements.plist" \
    --sign - "$app_path"
else
  codesign --force --deep --timestamp --options runtime \
    --entitlements "$repo_dir/packaging/macos/Entitlements.plist" \
    --sign "$APPLE_SIGNING_IDENTITY" "$app_path"
fi
lipo "$app_path/Contents/MacOS/p2pRemote" -verify_arch x86_64 arm64
# 防回归：GUI 应用与内嵌 service 必须报告本次构建版本。service 的版本串可能被
# 优化器拆进指令立即数（字节扫描不可靠），改为运行 --version 取真实值。
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist" | grep -qxF "$build_version"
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
    : "${APPLE_APP_PASSWORD:?Set APPLE_APP_PASSWORD}"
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
cp "$repo_dir/packaging/macos/top.p2premote.service.plist" \
  "$pkg_staging/Library/LaunchDaemons/top.p2premote.service.plist"
pkg_path="$repo_dir/flutter_client/build/p2premote-${build_version}-macos-universal.pkg"
rm -f "$pkg_path"
pkgbuild \
  --root "$pkg_staging" \
  --identifier top.p2premote.client \
  --version "$build_version" \
  --scripts "$repo_dir/scripts/macos-pkg" \
  --component-plist "$repo_dir/packaging/macos/component.plist" \
  "$pkg_path"

echo "Created $pkg_path"
