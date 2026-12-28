#!/usr/bin/env python3
"""Patch glibc aarch64 syscall sites in a nix-rootless upstream bundle.

Android's seccomp policy traps set_robust_list and rseq (and a few others)
before any LD_PRELOAD constructor can run, so the glibc loader/libc must be
patched at build time.  This script walks a bundle directory, finds
ld-linux-aarch64.so.1 and libc.so.6, and replaces the 4-byte `svc #0`
instructions at the known offsets with:
  - mov x0, #0          for set_robust_list sites (return success)
  - movn x0, #37        for the rest (return -ENOSYS)

Usage: nix-rootless-glibc.py <bundle-root>
"""
import os
import sys

# (relative-basename -> list of (offset, replacement-bytes))
PATCHES = {
    "ld-linux-aarch64.so.1": [
        (0x11B94, bytes.fromhex("000080d2")),  # set_robust_list -> mov x0,#0
        (0x11C60, bytes.fromhex("a0048092")),  # rseq -> movn x0,#37
    ],
    "libc.so.6": [
        (0x08FF88, bytes.fromhex("000080d2")),  # set_robust_list -> success
        (0x0CD0F4, bytes.fromhex("000080d2")),  # set_robust_list -> success
        (0x090238, bytes.fromhex("a0048092")),  # rseq -> -ENOSYS
        (0x10042C, bytes.fromhex("a0048092")),  # clone3 -> -ENOSYS
        (0x0E93D4, bytes.fromhex("a0048092")),  # close_range -> -ENOSYS
        (0x0EED84, bytes.fromhex("a0048092")),  # close_range -> -ENOSYS
        (0x0F4804, bytes.fromhex("a0048092")),  # statx -> -ENOSYS
        (0x0EF24C, bytes.fromhex("a0048092")),  # faccessat2 -> -ENOSYS
        (0x1020C4, bytes.fromhex("a0048092")),  # pidfd_open -> -ENOSYS
    ],
}

SVC = bytes.fromhex("010000d4")  # svc #0


def find_files(root):
    found = {}
    for dirpath, _, files in os.walk(root):
        for name in files:
            if name in PATCHES and name not in found:
                found[name] = os.path.join(dirpath, name)
    return found


def patch_file(path, sites):
    with open(path, "rb") as f:
        data = bytearray(f.read())
    changed = 0
    failed = 0
    for off, repl in sites:
        if off + 4 > len(data):
            print(f"  {path}: offset 0x{off:x} out of range", file=sys.stderr)
            failed += 1
            continue
        orig = bytes(data[off:off + 4])
        if orig == repl:
            # already patched
            changed += 1
            continue
        if orig != SVC:
            print(f"  {path}: unexpected bytes at 0x{off:x}: {orig.hex()} (expected {SVC.hex()})",
                  file=sys.stderr)
            failed += 1
            continue
        data[off:off + 4] = repl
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
