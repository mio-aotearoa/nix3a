#!/usr/bin/env python3
"""Patch glibc aarch64 syscall sites in a nix-rootless upstream bundle.

Android's seccomp policy traps set_robust_list and rseq (and a few others)
before any LD_PRELOAD constructor can run, so the glibc loader/libc must be
patched at build time.  This script walks a bundle directory, finds
ld-linux-aarch64.so.1 and libc.so.6, and replaces the 4-byte `svc #0`
instructions of the listed syscalls with:
  - mov x0, #0          for set_robust_list sites (return success)
  - movn x0, #37        for the rest (return -ENOSYS)

The sites are found by the `mov x8, #<nr>` that loads the syscall number
just before the `svc`, searched near the recorded offset.  Exact offsets
shift when glibc is rebuilt, so they only seed the search.

Usage: nix-rootless-glibc.py <bundle-root>
"""
import os
import sys

SUCCESS = bytes.fromhex("000080d2")  # mov x0, #0
ENOSYS = bytes.fromhex("a0048092")  # movn x0, #37
SVC = bytes.fromhex("010000d4")  # svc #0

# aarch64 `movz x8, #imm16` = 0xd2800008 | (imm16 << 5), little-endian.
def movz_x8(nr):
    return (0xD2800008 | (nr << 5)).to_bytes(4, "little")


# (relative-basename -> list of (offset, syscall-nr, replacement-bytes))
PATCHES = {
    "ld-linux-aarch64.so.1": [
        (0x11B94, 99, SUCCESS),  # set_robust_list -> success
        (0x11C60, 293, ENOSYS),  # rseq -> -ENOSYS
    ],
    "libc.so.6": [
        (0x08FF88, 99, SUCCESS),  # set_robust_list -> success
        (0x0CD0F4, 99, SUCCESS),  # set_robust_list -> success
        (0x090238, 293, ENOSYS),  # rseq -> -ENOSYS
        (0x10042C, 435, ENOSYS),  # clone3 -> -ENOSYS
        (0x0E93D4, 436, ENOSYS),  # close_range -> -ENOSYS
        (0x0EED84, 436, ENOSYS),  # close_range -> -ENOSYS
        (0x0F4804, 291, ENOSYS),  # statx -> -ENOSYS
        (0x0EF24C, 439, ENOSYS),  # faccessat2 -> -ENOSYS
        (0x1020C4, 434, ENOSYS),  # pidfd_open -> -ENOSYS
    ],
}


def find_files(root):
    found = {}
    for dirpath, _, files in os.walk(root):
        for name in files:
            if name in PATCHES and name not in found:
                found[name] = os.path.join(dirpath, name)
    return found


def find_svc(data, offset, nr, repl):
    """Find the `svc #0` (or its patch) after `mov x8, #nr` near `offset`."""
    movz = movz_x8(nr)
    start = max(0, offset - 16)
    end = min(len(data) - 4, offset + 16)
    for pos in range(start, end + 1, 4):
        if data[pos:pos + 4] != movz:
            continue
        for delta in (4, 8, 12):
            svc = pos + delta
            if data[svc:svc + 4] in (SVC, repl):
                return svc
    # Already patched (or the movz layout changed but the offset is exact).
    if data[offset:offset + 4] in (SVC, repl):
        return offset
    return None


def patch_file(path, sites):
    with open(path, "rb") as f:
        data = bytearray(f.read())
    changed = 0
    failed = 0
    for off, nr, repl in sites:
        if off + 4 > len(data):
            print(f"  {path}: offset 0x{off:x} out of range", file=sys.stderr)
            failed += 1
            continue
        svc = find_svc(data, off, nr, repl)
        if svc is None:
            orig = bytes(data[off:off + 4]).hex()
            print(
                f"  {path}: no svc for syscall {nr} near 0x{off:x} "
                f"(bytes there: {orig})",
                file=sys.stderr,
            )
            failed += 1
            continue
        if data[svc:svc + 4] == repl:
            changed += 1
            continue
        data[svc:svc + 4] = repl
        changed += 1
    if failed:
        print(f"FAILED: {failed} sites in {path}", file=sys.stderr)
        sys.exit(1)
    with open(path, "wb") as f:
        f.write(data)
    print(f"patched {changed}/{len(sites)} sites in {path}")


def main():
    if len(sys.argv) != 2:
        print("usage: nix-rootless-glibc.py <bundle-root>", file=sys.stderr)
        sys.exit(2)
    root = sys.argv[1]
    files = find_files(root)
    if not files:
        print("no glibc files found; nothing to patch")
        return
    for name, path in files.items():
        print(f"patching {path}")
        patch_file(path, PATCHES[name])


if __name__ == "__main__":
    main()
