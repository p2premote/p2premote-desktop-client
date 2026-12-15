"""Run DEB replacement/remove/purge scripts in an isolated dpkg root (sudo required)."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


REPOSITORY = Path(__file__).resolve().parents[2]


def run(*args):
    subprocess.run(args, check=True)


def copy_command(root, name):
    executable = Path(shutil.which(name))
    libraries = subprocess.check_output(['ldd', str(executable)], text=True)
    shutil.copy2(executable, root / 'bin' / name)
    for path in re.findall(r'(/[^\s()]+)', libraries):
        destination = root / path.lstrip('/')
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, destination)


def build_package(work, name, scripts, replaces, postrm=None):
    payload = work / name
    control = payload / 'DEBIAN'
    resources = payload / 'opt/p2premote/resources'
    control.mkdir(parents=True)
    resources.mkdir(parents=True)
    (control / 'control').write_text(
        f'Package: {name}\nVersion: 1.0\nArchitecture: all\n'
        f'Maintainer: p2pRemote\nDescription: package lifecycle fixture\n'
        f'Conflicts: {replaces}\nReplaces: {replaces}\n')
    for script in ('postinst', 'prerm', 'postrm'):
        (control / script).write_text((scripts / script).read_text())
        (control / script).chmod(0o755)
    if postrm is not None:
        (control / 'postrm').write_text(postrm)
    (control / 'preinst').write_text((REPOSITORY / 'packaging/linux/deb/preinst').read_text())
    (control / 'preinst').chmod(0o755)
    (resources / 'configure-installation').write_text(
        (REPOSITORY / 'packaging/linux/common/configure-installation.sh').read_text())
    (resources / 'configure-installation').chmod(0o755)
    (resources / 'payload').write_text(name)
    package = work / f'{name}.deb'
    run('dpkg-deb', '--root-owner-group', '--build', str(payload), str(package))
    return package


def main():
    if os.geteuid() != 0:
        raise SystemExit('Run with sudo; maintainer scripts execute inside a temporary chroot.')
    with tempfile.TemporaryDirectory(prefix='p2premote-package-replacement-') as directory:
        work = Path(directory)
        root = work / 'root'
        for path in ('bin', 'usr/bin', 'dev', 'etc/systemd/system',
                     'var/lib/dpkg/updates', 'var/lib/dpkg/info', 'var/lib/dpkg/triggers'):
            (root / path).mkdir(parents=True, exist_ok=True)
        (root / 'var/lib/dpkg/status').touch()
        for name in ('sh', 'id', 'mkdir', 'chmod', 'rm', 'cmp', 'sed', 'dpkg-query'):
            copy_command(root, name)
        systemctl = root / 'usr/bin/systemctl'
        systemctl.write_text('#!/bin/sh\nexit 0\n')
        systemctl.chmod(0o755)
        gui = build_package(work, 'p2premote',
                            REPOSITORY / 'flutter_client/packaging/linux', 'p2premote-headless')
        headless = build_package(work, 'p2premote-headless',
                                 REPOSITORY / 'packaging/linux/deb', 'p2premote')
        legacy_work = work / 'legacy'
        legacy_work.mkdir()
        legacy_headless = build_package(
            legacy_work, 'p2premote-headless', REPOSITORY / 'packaging/linux/deb', 'p2premote',
            postrm='''#!/bin/sh
set -e
case "$1" in
  remove|purge)
    rm -f /etc/systemd/system/p2premote-service.service
    rm -rf /opt/p2premote
    ;;
esac
''')
        legacy_gui_work = work / 'legacy-gui'
        legacy_gui_work.mkdir()
        legacy_gui = build_package(
            legacy_gui_work, 'p2premote', REPOSITORY / 'flutter_client/packaging/linux', 'p2premote-headless',
            postrm='''#!/bin/sh
set -e
if [ "$1" = purge ]; then
  rm -rf /opt/p2premote
fi
systemctl daemon-reload >/dev/null 2>&1 || true
''')

        def dpkg(*args):
            run('dpkg', f'--root={root}', *map(str, args))

        data = root / 'opt/p2premote/data/state.json'
        installed = root / 'opt/p2premote/resources/payload'
        dpkg('--install', legacy_headless)
        data.write_text('{"device_id":217,"device_uuid":"retained-device"}\n')
        original = data.read_text()
        for package, expected in ((gui, 'p2premote'), (headless, 'p2premote-headless'),
                                  (gui, 'p2premote')):
            dpkg('--install', package)
            assert data.read_text() == original, 'Replacement deleted machine data'
            assert installed.read_text() == expected, 'Old postrm deleted the new payload'
            if expected == 'p2premote':
                dpkg('--purge', 'p2premote-headless')
                assert data.read_text() == original and installed.read_text() == 'p2premote'
        dpkg('--remove', 'p2premote')
        assert data.read_text() == original, 'GUI remove deleted machine data'
        assert not installed.exists(), 'Package files survived removal'
        dpkg('--install', legacy_gui)
        dpkg('--install', headless)
        dpkg('--purge', 'p2premote')
        assert data.read_text() == original and installed.read_text() == 'p2premote-headless'
        dpkg('--remove', 'p2premote-headless')
        assert data.read_text() == original, 'Headless remove deleted machine data'
        dpkg('--purge', 'p2premote-headless')
        assert not (root / 'opt/p2premote').exists(), 'Explicit purge retained machine data'
        print('PASS released Headless → GUI, GUI ↔ Headless and ordinary remove preserve data; purge clears it')


if __name__ == '__main__':
    main()
