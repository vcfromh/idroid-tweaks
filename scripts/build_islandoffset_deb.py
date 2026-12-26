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


def tar_gz(entries):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w:gz', format=tarfile.PAX_FORMAT) as tf:
        for name, data, mode in entries:
            add_entry(tf, name, data, mode)
    return buf.getvalue()


def ar_member(name, payload):
    header = (f"{name + '/':<16}{0:<12}{0:<6}{0:<6}{0o100644:<8o}{len(payload):<10}".encode()
              + b'\x60\n')
    return header + payload + (b'\n' if len(payload) & 1 else b'')


def main():
    if len(sys.argv) != 3:
        raise SystemExit('usage: build_islandoffset_deb.py <dylib> <out-dir>')
    dylib_path = Path(sys.argv[1])
    out_dir = Path(sys.argv[2])
    root = Path(__file__).resolve().parent.parent
    control = (root / 'packaging/islandoffset/control').read_bytes()
    plist = (root / 'packaging/islandoffset/IslandOffset.plist').read_bytes()
    dylib = dylib_path.read_bytes()
    control_tar = tar_gz([('./control', control, 0o644)])
    data_tar = tar_gz([
        ('./var/jb/Library/MobileSubstrate/DynamicLibraries/IslandOffset.dylib', dylib, 0o755),
        ('./var/jb/Library/MobileSubstrate/DynamicLibraries/IslandOffset.plist', plist, 0o644),
    ])
    deb = (b'!<arch>\n' + ar_member('debian-binary', b'2.0\n')
           + ar_member('control.tar.gz', control_tar) + ar_member('data.tar.gz', data_tar))
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / 'dev.idroid.islandoffset_1.0.0_iphoneos-arm64.deb'
    out.write_bytes(deb)
    print(f'wrote {out} ({len(deb)} bytes)')


if __name__ == '__main__':
    main()
