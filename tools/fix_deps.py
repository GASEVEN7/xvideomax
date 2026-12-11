#!/usr/bin/env python3
"""Rewrite the CydiaSubstrate dependency of a Theos-built tweak so it points at
the CydiaSubstrate framework that ships inside the NeoFreeBird sideload app
(Frameworks/CydiaSubstrate.framework/CydiaSubstrate, resolvable via @rpath).
Works on thin and fat Mach-O files."""
import struct
import sys

OLD = b"/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
NEW = b"@rpath/CydiaSubstrate.framework/CydiaSubstrate"


def fix_slice(buf, base):
    if len(buf) < base + 32:
        return False
    magic = struct.unpack("<I", buf[base:base + 4])[0]
    if magic != 0xFEEDFACF:
        return False
    ncmds = struct.unpack("<I", buf[base + 16:base + 20])[0]
    off = base + 32
    changed = False
    for _ in range(ncmds):
        cmd, sz = struct.unpack("<2I", buf[off:off + 8])
        if cmd == 0xC:  # LC_LOAD_DYLIB
            nm_off = struct.unpack("<I", buf[off + 8:off + 12])[0]
            end = buf.find(b"\x00", off + nm_off)
            name = buf[off + nm_off:end]
            if name in (OLD, NEW):
                pad = sz - nm_off - len(NEW)
                if pad < 1:
                    raise SystemExit("dylib name too long for load command")
                buf[off + nm_off:off + sz] = NEW + b"\x00" * pad
                changed = True
        off += sz
    return changed


def main(path):
    data = bytearray(open(path, "rb").read())
    magic = struct.unpack(">I", bytes(data[:4]))[0]
    if magic == 0xCAFEBABE:
        n = struct.unpack(">I", bytes(data[4:8]))[0]
        ok = False
        for i in range(n):
            cpu, sub, off, size, align = struct.unpack(">5I", bytes(data[8 + 20 * i:28 + 20 * i]))
            ok = fix_slice(data, off) or ok
    else:
        ok = fix_slice(data, 0)
    if not ok:
        raise SystemExit("no CydiaSubstrate dependency found; linker output changed")
    open(path, "wb").write(data)
    print("patched", path)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: fix_deps.py <dylib>")
    main(sys.argv[1])
