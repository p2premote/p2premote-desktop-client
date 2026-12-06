#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")" && pwd)"
repository="$(dirname "$project")"
bundle="$project/build/linux/x64/release/bundle"
version="$(awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$project/pubspec.yaml")"
[[ "$(dpkg --print-architecture)" == amd64 ]] || { echo 'The Linux desktop bundle requires amd64' >&2; exit 1; }
for file in p2premote_client libp2premote_flutter.so lib/libapp.so lib/libflutter_linux_gtk.so data/icudtl.dat data/tray_icon.png resources/p2premote-service resources/p2premote-cli resources/wg resources/wireguard-go resources/web/index.html; do
  [[ -f "$bundle/$file" ]] || { echo "Missing $file; run build-linux.sh first" >&2; exit 1; }
done
bash "$repository/scripts/fetch-rustdesktiny-artifact.sh" linux-amd64
tiny_deb="$repository/src-tauri/resources/RustDeskTiny.deb"
work="$(mktemp -d "$project/build/deb.XXXXXX")"
trap 'rm -rf "$work"' EXIT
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
dpkg-deb --extract "$tiny_deb" "$work/tiny"
dpkg-deb --control "$tiny_deb" "$work/tiny-control"
[[ "$(dpkg-deb --field "$tiny_deb" Architecture)" == amd64 ]] || { echo 'RustDeskTiny must be amd64' >&2; exit 1; }
cp -a "$work/tiny/." "$root/"
for script in postinst prerm postrm; do
  install -m 0755 "$project/packaging/linux/$script" "$root/DEBIAN/$script"
done
install -m 0755 "$repository/packaging/linux/deb/preinst" "$root/DEBIAN/preinst"
mkdir -p "$work/shlibs/debian"
printf 'Source: p2premote\n\nPackage: p2premote\nArchitecture: amd64\n' > "$work/shlibs/debian/control"
depends="$(cd "$work/shlibs" && dpkg-shlibdeps -O --ignore-missing-info \
  -l"$gui/lib" -e"$gui/p2premote_client" -e"$gui/lib/libflutter_linux_gtk.so" \
  -e"$gui/libp2premote_flutter.so" -e"$prefix/resources/p2premote-service" \
  -e"$prefix/resources/p2premote-cli" | sed 's/^shlibs:Depends=//')"
tiny_depends="$(dpkg-deb --field "$tiny_deb" Depends)"
cat > "$root/DEBIAN/control" <<EOF
Package: p2premote
Version: $version
Architecture: amd64
Maintainer: p2pRemote Team <noreply@p2premote.invalid>
Section: net
Priority: optional
Depends: $depends, $tiny_depends, systemd, xdg-utils, iproute2, iptables, pkexec | policykit-1
Description: p2pRemote desktop client
 Flutter interface, background tunnel service, CLI, Web management and remote desktop.
EOF
output="$project/build/p2premote_${version}_amd64.deb"
dpkg-deb --root-owner-group -Zxz --build "$root" "$output"
printf '%s\n' "$output"
