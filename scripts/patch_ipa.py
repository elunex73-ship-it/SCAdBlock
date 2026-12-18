#!/usr/bin/env python3
"""Inject the SCAdBlock dylib into the SoundCloud IPA.

Adds one LC_LOAD_DYLIB command to the main SoundCloud binary (in the free space
after the load commands, no other byte of the binary changes) and adds
Payload/SoundCloud.app/Frameworks/scadblock.dylib.

Usage:
    python patch_ipa.py --src references/soundcloud.ipa --dylib scadblock.dylib --out soundcloud-adblock.ipa
"""

import argparse
import hashlib
import struct
import sys
import zipfile
from pathlib import Path

MAIN_BIN = "Payload/SoundCloud.app/SoundCloud"
FRAMEWORKS_DIR = "Payload/SoundCloud.app/Frameworks/"
DYLIB_NAME = "scadblock.dylib"
DYLIB_PATH = FRAMEWORKS_DIR + DYLIB_NAME
LOAD_PATH = "@executable_path/Frameworks/" + DYLIB_NAME
LC_LOAD_DYLIB = 0xC


def add_load_dylib(binary: bytes, path: str):
    """Return (new_binary, info) with an added LC_LOAD_DYLIB command."""
    if len(binary) < 32:
        raise ValueError("binary is too small")

    magic, cputype, _cpusub, filetype, ncmds, sizeofcmds = struct.unpack_from("<IiiIII", binary, 0)
    if magic != 0xFEEDFACF:
        raise ValueError(f"expected thin 64-bit Mach-O (0xFEEDFACF), got {hex(magic)}")
    if cputype != 0x0100000C:
        raise ValueError(f"expected arm64, got cputype {hex(cputype)}")
    if filetype != 2:
        raise ValueError(f"expected executable (2), got {filetype}")

    # Reject a second injection.
    off = 32
    min_section_off = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", binary, off)
        if cmdsize < 8:
            raise ValueError("bad load command size")
        if cmd == LC_LOAD_DYLIB:
            name_off = struct.unpack_from("<I", binary, off + 8)[0]
            name = binary[off + name_off: off + cmdsize].split(b"\0", 1)[0].decode("utf-8", "replace")
            if name == path:
                return binary, {"already": True}
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", binary, off + 64)[0]
            for j in range(nsects):
                so = off + 72 + j * 80
                _addr, _size, foff = struct.unpack_from("<QQI", binary, so + 32)
                if foff and (min_section_off is None or foff < min_section_off):
                    min_section_off = foff
        off += cmdsize

    path_bytes = path.encode("utf-8") + b"\0"
    cmdsize = (24 + len(path_bytes) + 7) & ~7
    insert_at = 32 + sizeofcmds
    if min_section_off is None or insert_at + cmdsize > min_section_off:
        raise ValueError("no free space in the load command area for a new LC_LOAD_DYLIB")

    # struct load_command { cmd, cmdsize }; struct dylib { name (lc_str offset), timestamp, current_version, compatibility_version }
    command = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 0, 0, 0) + path_bytes
    command += b"\0" * (cmdsize - len(command))
    if len(command) != cmdsize:
        raise ValueError("bad LC_LOAD_DYLIB size")

    out = bytearray(binary)
    out[insert_at:insert_at + cmdsize] = command
    struct.pack_into("<II", out, 16, ncmds + 1, sizeofcmds + cmdsize)

    info = {
        "already": False,
        "cmdsize": cmdsize,
        "insert_at": insert_at,
        "free_before": min_section_off - insert_at,
        "old_ncmds": ncmds,
        "new_ncmds": ncmds + 1,
        "old_sizeofcmds": sizeofcmds,
        "new_sizeofcmds": sizeofcmds + cmdsize,
    }
    return bytes(out), info


def check_dylib(data: bytes):
    magic, cputype, _cpusub, filetype, ncmds = struct.unpack_from("<IiiII", data, 0)
    if magic != 0xFEEDFACF or cputype != 0x0100000C or filetype != 6:
        raise ValueError("dylib is not an arm64 Mach-O dylib")
    off = 32
    cmds = {}
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        cmds[cmd] = cmds.get(cmd, 0) + 1
        if cmd == 0x32:
            platform = struct.unpack_from("<I", data, off + 8)[0]
            if platform != 2:
                raise ValueError("dylib is not built for iOS")
        off += cmdsize
    if cmds.get(0x1B, 0) < 1:
        raise ValueError("dylib has no LC_UUID")
    return cmds


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True)
    ap.add_argument("--dylib", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    src = Path(args.src)
    out = Path(args.out)
    dylib = Path(args.dylib).read_bytes()

    cmds = check_dylib(dylib)
    print("dylib ok:", len(dylib), "bytes, sha256", hashlib.sha256(dylib).hexdigest())
    print("  dylib load commands: LC_UUID", cmds.get(0x1B, 0), "LC_CODE_SIGNATURE", cmds.get(0x1D, 0))

    zin = zipfile.ZipFile(src)
    names = zin.namelist()
    if MAIN_BIN not in names:
        raise SystemExit("main binary not found in IPA")
    if DYLIB_PATH in names:
        raise SystemExit("IPA already contains " + DYLIB_PATH)
    if not any(n == FRAMEWORKS_DIR for n in names):
        raise SystemExit("Frameworks folder not found in IPA")

    original = zin.read(MAIN_BIN)
    patched, info = add_load_dylib(original, LOAD_PATH)
    if info.get("already"):
        raise SystemExit("main binary already loads " + LOAD_PATH)
    print("patched main binary:", info)

    changed = []
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, allowZip64=True) as w:
        for zi in zin.infolist():
            data = zin.read(zi.filename)
            if zi.filename == MAIN_BIN:
                data = patched
            copy = zipfile.ZipInfo(zi.filename, zi.date_time)
            copy.compress_type = zi.compress_type
            copy.external_attr = zi.external_attr
            copy.internal_attr = zi.internal_attr
            copy.create_system = zi.create_system
            w.writestr(copy, data)

        ni = zipfile.ZipInfo(DYLIB_PATH, zin.getinfo(MAIN_BIN).date_time)
        ni.compress_type = zipfile.ZIP_DEFLATED
        ni.external_attr = 0o100644 << 16
        ni.create_system = 3
        w.writestr(ni, dylib)

    # --- verify ---
    zc = zipfile.ZipFile(out)
    cnames = zc.namelist()
    assert len(cnames) == len(names) + 1, "entry count mismatch"
    assert len(set(cnames)) == len(cnames), "duplicate entries"
    assert zc.testzip() is None, "zip CRC error"
    assert all(n.startswith("Payload/") for n in cnames), "entry outside Payload/"
    assert zc.read(DYLIB_PATH) == dylib, "dylib bytes differ"

    new_main = zc.read(MAIN_BIN)
    assert len(new_main) == len(original), "main binary size changed"
    # Only the header bytes (up to the load command area) may differ.
    header_end = 32 + info["new_sizeofcmds"]
    assert new_main[header_end:] == original[header_end:], "main binary changed after load commands"
    m, cpu, sub, ft, ncmds, sc = struct.unpack_from("<IiiIII", new_main, 0)
    assert (ncmds, sc) == (info["new_ncmds"], info["new_sizeofcmds"]), "header not updated"

    # Every other entry must be byte-identical to the source.
    base = {zi.filename: zin.read(zi.filename) for zi in zin.infolist()}
    for n in cnames:
        if n in (MAIN_BIN, DYLIB_PATH):
            continue
        assert zc.read(n) == base[n], f"unexpected change in {n}"
    assert zc.read("Payload/SoundCloud.app/Info.plist") == base["Payload/SoundCloud.app/Info.plist"], "Info.plist changed"

    sha = hashlib.sha256(out.read_bytes()).hexdigest()
    print("entries:", len(cnames), "(was", len(names), ")")
    print("output:", out, out.stat().st_size, "bytes")
    print("sha256:", sha)


if __name__ == "__main__":
    sys.exit(main())
