#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")" && pwd)"
repository="$(dirname "$project")"
architecture="$(dpkg --print-architecture)"
case "$architecture" in
  amd64) flutter_arch=x64; elf_machine='Advanced Micro Devices X86-64'; tiny_name=RustDeskTiny.deb ;;
  arm64) flutter_arch=arm64; elf_machine=AArch64; tiny_name=RustDeskTiny-arm64.deb ;;
  *) echo 'The Linux desktop bundle requires amd64 or arm64' >&2; exit 1 ;;
esac
bundle="$project/build/linux/$flutter_arch/release/bundle"
version="$(awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$project/pubspec.yaml")"
for file in p2premote_client libp2premote_flutter.so lib/libapp.so lib/libflutter_linux_gtk.so data/icudtl.dat data/tray_icon.png resources/p2premote-service resources/p2premote-cli resources/wg resources/wireguard-go resources/web/index.html; do
  [[ -f "$bundle/$file" ]] || { echo "Missing $file; run build-linux.sh first" >&2; exit 1; }
done
extract_deb_member() {
  local archive="$1"
  local prefix="$2"
  local destination="$3"
  local member
  member="$(ar t "$archive" | awk -v prefix="$prefix" 'index($0, prefix ".tar") == 1 { print; exit }')"
  [[ -n "$member" ]] || { echo "missing $prefix archive in $archive" >&2; exit 1; }
  mkdir -p "$destination"
  case "$member" in
    *.zst) ar p "$archive" "$member" | zstd -dc | tar -xf - -C "$destination" ;;
    *.xz) ar p "$archive" "$member" | tar -xJf - -C "$destination" ;;
    *.gz) ar p "$archive" "$member" | tar -xzf - -C "$destination" ;;
    *) echo "unsupported deb member compression: $member" >&2; exit 1 ;;
  esac
}

if [[ -n "${RUSTDESK_TINY_DEB:-}" ]]; then
  tiny_deb="$RUSTDESK_TINY_DEB"
else
  bash "$repository/scripts/fetch-rustdesktiny-artifact.sh" "linux-$architecture"
  tiny_deb="$repository/src-tauri/resources/$tiny_name"
fi
for file in p2premote_client libp2premote_flutter.so lib/libapp.so lib/libflutter_linux_gtk.so resources/p2premote-service resources/p2premote-cli resources/p2premote-notifier resources/wg resources/wireguard-go; do
  readelf -h "$bundle/$file" | grep -q "Machine:.*$elf_machine" || {
    echo "Bundle file is not $architecture: $file" >&2; exit 1;
  }
done
work="$(mktemp -d "$project/build/deb.XXXXXX")"
trap 'rm -rf "$work"' EXIT
extract_deb_member "$tiny_deb" control "$work/tiny-control"
tiny_control="$work/tiny-control/control"
tiny_arch="$(awk '/^Architecture:/ { print $2; exit }' "$tiny_control")"
[[ "$tiny_arch" == "$architecture" ]] || {
  echo "RustDeskTiny must be $architecture (found $tiny_arch): $tiny_deb" >&2; exit 1;
}
root="$work/root"
prefix="$root/opt/p2premote"
gui="$prefix/gui"
mkdir -p "$gui/lib" "$gui/data" "$prefix/resources" "$root/DEBIAN"
# Only immutable application assets belong in the package.
cp "$bundle/p2premote_client" "$bundle/libp2premote_flutter.so" "$gui/"
cp -a "$bundle/lib/." "$gui/lib/"
cp -a "$bundle/data/flutter_assets" "$bundle/data/icudtl.dat" "$bundle/data/tray_icon.png" "$gui/data/"
cp -a "$bundle/resources/." "$prefix/resources/"
install -m 0755 "$repository/packaging/linux/common/configure-installation.sh" "$prefix/resources/configure-installation"
find "$prefix" -type d -exec chmod 0755 {} +
find "$prefix" -type f -exec chmod 0644 {} +
chmod 0755 "$gui/p2premote_client" "$prefix/resources/"{p2premote-service,p2premote-cli,p2premote-notifier,wg,wireguard-go,configure-installation}
install -m 0755 "$project/packaging/linux/p2premote" "$prefix/p2premote"
install -d -m 0755 "$root/usr/bin"
ln -s /opt/p2premote/p2premote "$root/usr/bin/p2premote"
ln -s /opt/p2premote/resources/p2premote-cli "$root/usr/bin/p2premote-cli"
install -D -m 0644 "$project/packaging/linux/p2premote.desktop" "$root/usr/share/applications/top.p2premote.client.desktop"
install -D -m 0644 "$project/packaging/linux/top.p2premote.client.service" "$root/usr/share/dbus-1/services/top.p2premote.client.service"
install -D -m 0644 "$repository/src-tauri/icons/icon.png" "$root/usr/share/icons/hicolor/256x256/apps/p2premote.png"
install -D -m 0644 "$repository/packaging/linux/common/p2premote-service.service" "$root/lib/systemd/system/p2premote-service.service"
extract_deb_member "$tiny_deb" data "$work/tiny"
cp -a "$work/tiny/." "$root/"
for script in postinst prerm postrm; do
  install -m 0755 "$project/packaging/linux/$script" "$root/DEBIAN/$script"
done
install -m 0755 "$repository/packaging/linux/deb/preinst" "$root/DEBIAN/preinst"
mkdir -p "$work/shlibs/debian"
printf 'Source: p2premote\n\nPackage: p2premote\nArchitecture: %s\n' "$architecture" > "$work/shlibs/debian/control"
tiny_gui="$root/usr/share/rustdesktiny"
tiny_elf_arguments=(-l"$tiny_gui/lib" -e"$tiny_gui/rustdesktiny")
while IFS= read -r -d '' library; do
  tiny_elf_arguments+=(-e"$library")
done < <(find "$tiny_gui/lib" -type f \( -name '*.so' -o -name '*.so.*' \) -print0)
depends="$(cd "$work/shlibs" && dpkg-shlibdeps -O --ignore-missing-info \
  -l"$gui/lib" -e"$gui/p2premote_client" -e"$gui/lib/libflutter_linux_gtk.so" \
  -e"$gui/libp2premote_flutter.so" -e"$prefix/resources/p2premote-service" \
  -e"$prefix/resources/p2premote-cli" "${tiny_elf_arguments[@]}" | awk '/^shlibs:Depends=/ { sub(/^shlibs:Depends=/, ""); print; exit }')"
tiny_depends="$(sed -n '/^Depends:/{s/^Depends:[ \t]*//p;q;}' "$tiny_control")"
cat > "$root/DEBIAN/control" <<EOF
Package: p2premote
Version: $version
Architecture: $architecture
Maintainer: p2pRemote Team <noreply@p2premote.invalid>
Section: net
Priority: optional
Depends: $depends, $tiny_depends, systemd, xdg-utils, iproute2, iptables, pkexec | policykit-1, fonts-noto-cjk
Description: p2pRemote desktop client
 Flutter interface, background tunnel service, CLI, Web management and remote desktop.
EOF
output="$project/build/p2premote_${version}_${architecture}.deb"
dpkg-deb --root-owner-group -Zxz --build "$root" "$output"
printf '%s\n' "$output"
