%define _build_id_links none
%define __strip /bin/true
%define __os_install_post %{nil}

Name:           p2premote
Version:        %{pkg_version}
Release:        %{pkg_release}
Summary:        p2pRemote desktop client
License:        Proprietary
BuildArch:      %{pkg_arch}
AutoReqProv:    no
Conflicts:      p2premote-headless
Requires:       systemd
Requires:       iproute
Requires:       iptables
Requires:       xdg-utils
Requires:       polkit
Requires:       libgtk-3.so.0()(64bit)
Requires:       libglib-2.0.so.0()(64bit)
Requires:       libcairo.so.2()(64bit)
Requires:       libpango-1.0.so.0()(64bit)
Requires:       libfontconfig.so.1()(64bit)
Requires:       libepoxy.so.0()(64bit)

%description
p2pRemote desktop client with Flutter interface, background tunnel service,
CLI, Web management, external remote tools and on-demand remote desktop.

%install
mkdir -p %{buildroot}
cp -a %{payload_root}/. %{buildroot}/

%files
%defattr(-,root,root,-)
/opt/p2premote
/usr/bin/p2premote
/usr/bin/p2premote-cli
/lib/systemd/system/p2premote-service.service
/usr/share/applications/top.p2premote.client.desktop
/usr/share/dbus-1/services/top.p2premote.client.service
/usr/share/icons/hicolor/256x256/apps/p2premote.png

%pre
if command -v systemctl >/dev/null 2>&1; then
  systemctl stop p2premote-service.service >/dev/null 2>&1 || true
fi

%post
/opt/p2premote/resources/configure-installation
if [ -f /etc/systemd/system/p2premote-service.service ] && \
   cmp -s /etc/systemd/system/p2premote-service.service \
     /lib/systemd/system/p2premote-service.service; then
  rm -f /etc/systemd/system/p2premote-service.service
fi
if command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload >/dev/null 2>&1 || true
  if [ "$1" -eq 1 ]; then
    systemctl enable p2premote-service.service >/dev/null 2>&1 || true
  fi
  if [ -d /run/systemd/system ]; then
    if systemctl is-enabled --quiet p2premote-service.service; then
      systemctl restart p2premote-service.service >/dev/null 2>&1 || true
    fi
  fi
fi
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
fi

%preun
if command -v systemctl >/dev/null 2>&1; then
  systemctl stop p2premote-service.service >/dev/null 2>&1 || true
  if [ "$1" -eq 0 ]; then
    systemctl disable p2premote-service.service >/dev/null 2>&1 || true
  fi
fi

%postun
if [ "$1" -eq 0 ]; then
  rm -f /etc/systemd/system/p2premote-service.service
fi
if command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl reset-failed p2premote-service.service >/dev/null 2>&1 || true
fi
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
fi
