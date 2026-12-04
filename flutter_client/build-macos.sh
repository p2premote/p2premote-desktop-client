#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")" && pwd)"
version="$(awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$project/pubspec.yaml")"
exec bash "$project/../scripts/build-macos.sh" -v "$version" --flutter "$@"
