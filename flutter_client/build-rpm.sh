#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")" && pwd)"
repository="$(dirname "$project")"
case "$(uname -m)" in
  x86_64)
    flutter_arch=x64
    rpm_arch=x86_64
    elf_machine='Advanced Micro Devices X86-64'
    ;;
  aarch64|arm64)
    flutter_arch=arm64
    rpm_arch=aarch64
    elf_machine=AArch64
    ;;
  *)
    echo 'The Linux desktop RPM bundle requires x86_64 or aarch64' >&2
    exit 1
    ;;
esac

bundle="$project/build/linux/$flutter_arch/release/bundle"
version="$(awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$project/pubspec.yaml")"

for file in p2premote_client libp2premote_flutter.so lib/libapp.so lib/libflutter_linux_gtk.so data/icudtl.dat data/tray_icon.png resources/p2premote-service resources/p2premote-cli resources/p2premote-notifier resources/wg resources/wireguard-go resources/web/index.html; do
  [[ -f "$bundle/$file" ]] || { echo "Missing $file; run build-linux.sh first" >&2; exit 1; }
done
for file in p2premote_client libp2premote_flutter.so lib/libapp.so lib/libflutter_linux_gtk.so resources/p2premote-service resources/p2premote-cli resources/p2premote-notifier resources/wg resources/wireguard-go; do
  readelf -h "$bundle/$file" | grep -q "Machine:.*$elf_machine" || {
    echo "Bundle file is not $rpm_arch: $file" >&2
    exit 1
  }
done

# Stage on native container /tmp so rpmbuild preserves proper Unix permissions.
work="$(mktemp -d "/tmp/p2premote-gui-rpm.XXXXXX")"
trap 'rm -rf "$work"' EXIT
payload="$work/payload"
topdir="$work/rpmbuild"
prefix="$payload/opt/p2premote"
gui="$prefix/gui"
mkdir -p "$gui/lib" "$gui/data" "$prefix/resources" \
  "$topdir/BUILD" "$topdir/BUILDROOT" "$topdir/RPMS" "$topdir/SOURCES" "$topdir/SPECS" "$topdir/SRPMS"

# Only immutable application assets belong in the package. RustDeskTiny is downloaded on demand.
cp "$bundle/p2premote_client" "$bundle/libp2premote_flutter.so" "$gui/"
cp -a "$bundle/lib/." "$gui/lib/"
cp -a "$bundle/data/flutter_assets" "$bundle/data/icudtl.dat" "$bundle/data/tray_icon.png" "$gui/data/"
cp -a "$bundle/resources/." "$prefix/resources/"
install -m 0755 "$repository/packaging/linux/common/configure-installation.sh" "$prefix/resources/configure-installation"

# Bundle Debian-built Ayatana & dbusmenu shared libs (glibc <= 2.28) into $ORIGIN/lib
# so RPM distributions without libayatana-appindicator in default repos (RHEL/Rocky/openEuler/Kylin)
# can install and run the GUI without missing tray dependencies.
bundle_tray_libs() {
  local target_bin="$1"
  local found=1
  while [[ "$found" -eq 1 ]]; do
    found=0
    local lib_line soname lib_path
    while IFS= read -r lib_line; do
      soname="$(awk '{print $1}' <<<"$lib_line")"
      lib_path="$(awk '{print $3}' <<<"$lib_line")"
      case "$soname" in
        libayatana-*.so*|libdbusmenu-*.so*)
          if [[ -f "$lib_path" && ! -f "$gui/lib/$soname" ]]; then
            cp -L "$lib_path" "$gui/lib/$soname"
            chmod 0644 "$gui/lib/$soname"
            if command -v patchelf >/dev/null 2>&1; then
              patchelf --set-rpath '$ORIGIN' "$gui/lib/$soname" || true
            fi
            found=1
          fi
          ;;
      esac
    done < <(ldd "$target_bin" "$gui"/lib/libayatana-*.so* "$gui"/lib/libdbusmenu-*.so* 2>/dev/null || true)
  done
}
bundle_tray_libs "$gui/p2premote_client"

find "$prefix" -type d -exec chmod 0755 {} +
find "$prefix" -type f -exec chmod 0644 {} +
chmod 0755 "$gui/p2premote_client" "$prefix/resources/"{p2premote-service,p2premote-cli,p2premote-notifier,wg,wireguard-go,configure-installation}
install -m 0755 "$project/packaging/linux/p2premote" "$prefix/p2premote"
install -d -m 0755 "$payload/usr/bin"
ln -s /opt/p2premote/p2premote "$payload/usr/bin/p2premote"
ln -s /opt/p2premote/resources/p2premote-cli "$payload/usr/bin/p2premote-cli"
install -D -m 0644 "$project/packaging/linux/p2premote.desktop" "$payload/usr/share/applications/top.p2premote.client.desktop"
install -D -m 0644 "$project/packaging/linux/top.p2premote.client.service" "$payload/usr/share/dbus-1/services/top.p2premote.client.service"
install -D -m 0644 "$repository/resources/icons/icon.png" "$payload/usr/share/icons/hicolor/256x256/apps/p2premote.png"
install -D -m 0644 "$repository/packaging/linux/common/p2premote-service.service" "$payload/lib/systemd/system/p2premote-service.service"

rpmbuild -bb "$project/packaging/linux/p2premote-gui.spec" \
  --target "$rpm_arch" \
  --define "_topdir $topdir" \
  --define "pkg_version $version" \
  --define "pkg_release 1" \
  --define "pkg_arch $rpm_arch" \
  --define "payload_root $payload"

rpm_file="$(find "$topdir/RPMS" -type f -name '*.rpm' -print -quit)"
[[ -n "$rpm_file" ]] || { echo "rpmbuild completed without producing an rpm file" >&2; exit 1; }
output="$project/build/p2premote-${version}-1.${rpm_arch}.rpm"
cp "$rpm_file" "$output"
printf '%s\n' "$output"
