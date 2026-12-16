#!/usr/bin/env python3
#
# Usage: symbols-by-build-id.py <symbols dir> <output dir>
#
# For every ELF file with a GNU build id below <symbols dir> (the unstripped
# binaries of symbols.tar.zst), creates <output dir>/<build id>.debug as a hard
# link to it (a copy if linking fails). That is the layout of the cache of the
# debuginfod client that Lepton's Android images use to symbolize crash
# backtraces (/debuginfo.cache in the container, ~/.cache/debuginfod_client on
# the device), so files put there are used without any debuginfod server.
# Used by deploy-pipeline.sh --symbols.

import os
import shutil
import struct
import sys

SHT_NOTE = 7
NT_GNU_BUILD_ID = 3


def build_id(path):
    """GNU build id of an ELF file as lowercase hex, or None."""
    try:
        with open(path, "rb") as f:
            ident = f.read(16)
            if len(ident) < 16 or ident[:4] != b"\x7fELF":
                return None
            is64 = ident[4] == 2
            end = "<" if ident[5] == 1 else ">"
            if is64:
                hdr = f.read(48)
                shoff, = struct.unpack_from(end + "Q", hdr, 24)
                shentsize, shnum = struct.unpack_from(end + "HH", hdr, 42)
            else:
                hdr = f.read(36)
                shoff, = struct.unpack_from(end + "I", hdr, 16)
                shentsize, shnum = struct.unpack_from(end + "HH", hdr, 30)
            if not shoff or not shnum:
                return None
            f.seek(shoff)
            sections = f.read(shentsize * shnum)
            for i in range(shnum):
                sh = sections[i * shentsize:(i + 1) * shentsize]
                sh_type, = struct.unpack_from(end + "I", sh, 4)
                if is64:
                    offset, size = struct.unpack_from(end + "QQ", sh, 24)
                else:
                    offset, size = struct.unpack_from(end + "II", sh, 16)
                if sh_type != SHT_NOTE or size > 1 << 20:
                    continue
                f.seek(offset)
                notes = f.read(size)
                pos = 0
                while pos + 12 <= len(notes):
                    namesz, descsz, ntype = struct.unpack_from(end + "III", notes, pos)
                    name_start = pos + 12
                    desc_start = name_start + ((namesz + 3) & ~3)
                    desc_end = desc_start + descsz
                    if desc_end > len(notes):
                        break
                    if ntype == NT_GNU_BUILD_ID and notes[name_start:name_start + namesz].rstrip(b"\0") == b"GNU":
                        return notes[desc_start:desc_end].hex()
                    pos = desc_start + ((descsz + 3) & ~3)
    except (OSError, struct.error):
        pass
    return None


def main():
    if len(sys.argv) != 3:
        sys.exit("Usage: symbols-by-build-id.py <symbols dir> <output dir>")
    root, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    count = 0
    for dirpath, _, names in os.walk(root):
        for name in sorted(names):
            path = os.path.join(dirpath, name)
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            bid = build_id(path)
            if not bid:
                continue
            dest = os.path.join(out, bid + ".debug")
            if os.path.exists(dest):
                continue
            try:
                os.link(path, dest)
            except OSError:
                shutil.copyfile(path, dest)
            count += 1
    print("%d files with a build id" % count)


if __name__ == "__main__":
    main()
