#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")" && pwd)"
repository="$(dirname "$project")"
flutter_bin="${FLUTTER:-flutter}"
case "$(uname -m)" in
  x86_64) flutter_arch=x64; go_arch=amd64; release_arch=x64 ;;
  aarch64|arm64) flutter_arch=arm64; go_arch=arm64; release_arch=aarch64 ;;
  *) echo 'Linux desktop builds require an x64 or ARM64 Linux host' >&2; exit 1 ;;
esac
export P2PREMOTE_CLIENT_VERSION
P2PREMOTE_CLIENT_VERSION="$(awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$project/pubspec.yaml")"
export P2PREMOTE_RELEASE_TARGET="linux-gui-$release_arch"
cargo_arguments=(
  --manifest-path "$repository/Cargo.toml"
  -p p2premote-flutter -p p2premote-service -p p2premote-cli -p p2premote-notifier
  --release --target-dir "$project/build/native/linux"
)
cargo +1.77.2 build "${cargo_arguments[@]}"
cd "$project"
"$flutter_bin" build linux --release --target-platform "linux-$flutter_arch" "--dart-define=P2PREMOTE_CLIENT_VERSION=$P2PREMOTE_CLIENT_VERSION"
bundle="$project/build/linux/$flutter_arch/release/bundle"
cp "$project/build/native/linux/release/libp2premote_flutter.so" "$bundle/"
mkdir -p "$bundle/resources"
for binary in p2premote-service p2premote-cli p2premote-notifier; do
  cp "$project/build/native/linux/release/$binary" "$bundle/resources/"
done
cp "$repository/resources/.p2premote_default.json" "$bundle/resources/"
FLUTTER="$flutter_bin" node "$repository/scripts/build-flutter-web.mjs"
mkdir -p "$bundle/resources/web"
cp -a "$repository/resources/web/." "$bundle/resources/web/"
bash "$repository/scripts/build-wireguard-go.sh" -o "$bundle/resources/wireguard-go" -a "$go_arch" -s "$(dirname "$repository")/p2premote-wg-ffi"
bash "$repository/scripts/build-wireguard-tools.sh" -o "$bundle/resources/wg" -a "$go_arch"
printf '%s\n' "$bundle"
