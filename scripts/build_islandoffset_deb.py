#!/usr/bin/env python3
import io
import sys
import tarfile
import time
from pathlib import Path


def add_entry(tf, name, data, mode):
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = mode
    info.mtime = int(time.time())
    tf.addfile(info, io.BytesIO(data))


def add_dir(tf, name, mode=0o755):
    info = tarfile.TarInfo(name.rstrip('/') + '/')
    info.type = tarfile.DIRTYPE
    info.mode = mode
    info.mtime = int(time.time())
    tf.addfile(info)


def tar_gz(entries, with_dirs=False):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w:gz', format=tarfile.PAX_FORMAT) as tf:
        if with_dirs:
            dirs = set()
            for name, _data, _mode in entries:
                parent = name.rsplit('/', 1)[0]
                while parent and parent != '.':
                    dirs.add(parent)
                    parent = parent.rsplit('/', 1)[0] if '/' in parent else ''
            for d in sorted(dirs):
                add_dir(tf, d)
        for name, data, mode in entries:
            add_entry(tf, name, data, mode)
    return buf.getvalue()


def ar_member(name, payload):
    header = (f"{name + '/':<16}{0:<12}{0:<6}{0:<6}{0o100644:<8o}{len(payload):<10}".encode()
              + b'\x60\n')
    return header + payload + (b'\n' if len(payload) & 1 else b'')


def main():
    if len(sys.argv) != 4:
        raise SystemExit('usage: build_islandoffset_deb.py <dylib> <prefs-bundle-dir> <out-dir>')
    dylib_path = Path(sys.argv[1])
    bundle_dir = Path(sys.argv[2])
    out_dir = Path(sys.argv[3])
    root = Path(__file__).resolve().parent.parent
    control = (root / 'packaging/islandoffset/control').read_bytes()
    plist = (root / 'packaging/islandoffset/IslandOffset.plist').read_bytes()
    entry = (root / 'packaging/islandoffset/IslandOffsetPrefs.plist').read_bytes()
    dylib = dylib_path.read_bytes()
    entries = [
        ('./var/jb/Library/MobileSubstrate/DynamicLibraries/IslandOffset.dylib', dylib, 0o755),
        ('./var/jb/Library/MobileSubstrate/DynamicLibraries/IslandOffset.plist', plist, 0o644),
        ('./var/jb/Library/PreferenceLoader/Preferences/IslandOffsetPrefs.plist', entry, 0o644),
    ]
    for path in sorted(bundle_dir.rglob('*')):
        if path.is_file():
            rel = path.relative_to(bundle_dir).as_posix()
            entries.append((f'./var/jb/Library/PreferenceBundles/IslandOffsetPrefs.bundle/{rel}',
                            path.read_bytes(), 0o755 if rel == 'IslandOffsetPrefs' else 0o644))
    control_tar = tar_gz([('./control', control, 0o644)])
    data_tar = tar_gz(entries, with_dirs=True)
    deb = (b'!<arch>\n' + ar_member('debian-binary', b'2.0\n')
           + ar_member('control.tar.gz', control_tar) + ar_member('data.tar.gz', data_tar))
    out_dir.mkdir(parents=True, exist_ok=True)
    version = next(line.split(':', 1)[1].strip() for line in control.decode().splitlines() if line.startswith('Version:'))
    out = out_dir / f'dev.idroid.islandoffset_{version}_iphoneos-arm64.deb'
    out.write_bytes(deb)
    print(f'wrote {out} ({len(deb)} bytes)')


if __name__ == '__main__':
    main()
