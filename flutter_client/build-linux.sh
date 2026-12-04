#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")" && pwd)"
repository="$(dirname "$project")"
flutter_bin="${FLUTTER:-flutter}"
export P2PREMOTE_CLIENT_VERSION
P2PREMOTE_CLIENT_VERSION="$(awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$project/pubspec.yaml")"
export P2PREMOTE_RELEASE_TARGET=linux-gui-x64
cargo_arguments=(
  --manifest-path "$repository/Cargo.toml"
  -p p2premote-flutter -p p2premote-service -p p2premote-cli -p p2premote-notifier
  --release --target-dir "$project/build/native/linux"
)
cargo +1.77.2 build "${cargo_arguments[@]}"
cd "$project"
"$flutter_bin" build linux --release
bundle="$project/build/linux/x64/release/bundle"
cp "$project/build/native/linux/release/libp2premote_flutter.so" "$bundle/"
mkdir -p "$bundle/resources"
for binary in p2premote-service p2premote-cli p2premote-notifier; do
  cp "$project/build/native/linux/release/$binary" "$bundle/resources/"
done
cp "$repository/src-tauri/resources/.p2premote_default.json" "$bundle/resources/"
if [[ ! -f "$repository/dist/index.html" ]]; then
  (cd "$repository" && npm ci && npm run build)
fi
mkdir -p "$bundle/resources/web"
cp -a "$repository/dist/." "$bundle/resources/web/"
bash "$repository/scripts/build-wireguard-go.sh" -o "$bundle/resources/wireguard-go" -a amd64 -s "$(dirname "$repository")/p2premote-wg-ffi"
bash "$repository/scripts/build-wireguard-tools.sh" -o "$bundle/resources/wg" -a amd64
printf '%s\n' "$bundle"
