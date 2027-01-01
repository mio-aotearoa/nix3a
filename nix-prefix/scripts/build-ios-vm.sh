#!/usr/bin/env bash
# Boot an Alpine aarch64 VM and build the exact /var/jb/nix/store iOS payload.
# The VM is an aarch64-linux builder; target packages are arm64 iOS binaries.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NIX_PREFIX_DIR="${NIX_IOS_PREFIX_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
VM_DIR="${NIX_IOS_VM_DIR:-/tmp/nix-prefix-ios-vm}"
OUT_DIR="$PWD/result/ios-stage2-vm"
SDK_PATH="${IOS_SDK_PATH:-}"
NIXPKGS_PATH="${NIXPKGS_PATH:-}"
QEMU_BIN="${QEMU_BIN:-}"
NIX_ONLY=0
DRY_RUN=0
JOBS=4
MEMORY_MB=16384
CPUS=4
TMPFS_SIZE=14G
ALPINE_VERSION=3.21
NIX_VERSION=2.34.9

usage() {
  cat <<'EOF'
Usage: build-ios-vm.sh [options]

Boot an Alpine aarch64 VM, cross-build the prefixed /var/jb/nix/store
iOS payload, and copy the result to the host output directory.

Options:
  --sdk PATH        iPhoneOS.sdk path (default: xcrun or Xcode path).
  --nixpkgs PATH    Nixpkgs source tree (default: resolve locked flake input).
  --vm-dir DIR      VM cache, serial log, and shared folder (default: /tmp/nix-prefix-ios-vm).
  --out-dir DIR     Host output directory (default: ./result/ios-stage2-vm).
  --jobs N          Nix max-jobs and cores inside the VM (default: 4).
  --memory MB       VM memory in MiB (default: 16384).
  --cpus N          VM CPU count (default: 4).
  --tmpfs-size SZ   VM root tmpfs size (default: 14G).
  --nix-only        Build only the target Nix package.
  --dry-run         Evaluate the build plan only.
  --help            Show this help.

Environment:
  QEMU_BIN          QEMU system-aarch64 binary (default: PATH or flake qemu).
  NIX_IOS_VM_DIR    Default for --vm-dir.
  IOS_SDK_PATH      Default for --sdk.
  NIXPKGS_PATH      Default for --nixpkgs.
EOF
}

die() {
  echo "Error: $*" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --sdk)
      [ "$#" -ge 2 ] || die "--sdk needs an argument"
      SDK_PATH="$2"
      shift 2
      ;;
    --nixpkgs)
      [ "$#" -ge 2 ] || die "--nixpkgs needs an argument"
      NIXPKGS_PATH="$2"
      shift 2
      ;;
    --vm-dir)
      [ "$#" -ge 2 ] || die "--vm-dir needs an argument"
      VM_DIR="$2"
      shift 2
      ;;
    --out-dir)
      [ "$#" -ge 2 ] || die "--out-dir needs an argument"
      OUT_DIR="$2"
      shift 2
      ;;
    --jobs)
      [ "$#" -ge 2 ] || die "--jobs needs an argument"
      JOBS="$2"
      shift 2
      ;;
    --memory)
      [ "$#" -ge 2 ] || die "--memory needs an argument"
      MEMORY_MB="$2"
      shift 2
      ;;
    --cpus)
      [ "$#" -ge 2 ] || die "--cpus needs an argument"
      CPUS="$2"
      shift 2
      ;;
    --tmpfs-size)
      [ "$#" -ge 2 ] || die "--tmpfs-size needs an argument"
      TMPFS_SIZE="$2"
      shift 2
      ;;
    --nix-only)
      NIX_ONLY=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1"
      ;;
  esac
done

for value in "$JOBS" "$MEMORY_MB" "$CPUS"; do
  case "$value" in
    ''|*[!0-9]*|0) die "numeric options must be positive integers" ;;
  esac
done

HOST_SYSTEM=""
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    HOST_SYSTEM="aarch64-darwin"
    ACCEL_ARGS=(-accel hvf -cpu host)
    ;;
  Linux-aarch64|Linux-arm64)
    HOST_SYSTEM="aarch64-linux"
    if [ -e /dev/kvm ]; then
      ACCEL_ARGS=(-accel kvm -cpu host)
    else
      ACCEL_ARGS=(-accel tcg -cpu max)
    fi
    ;;
  Darwin-x86_64)
    HOST_SYSTEM="x86_64-darwin"
    ACCEL_ARGS=(-accel tcg -cpu max)
    ;;
  Linux-x86_64)
    HOST_SYSTEM="x86_64-linux"
    ACCEL_ARGS=(-accel tcg -cpu max)
    ;;
  *)
    die "unsupported host: $(uname -s)-$(uname -m)"
    ;;
esac

if [ -z "$SDK_PATH" ]; then
  if command -v xcrun >/dev/null 2>&1; then
    SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
  fi
fi
if [ -z "$SDK_PATH" ]; then
  SDK_PATH="/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
fi
[ -d "$SDK_PATH" ] || die "iPhoneOS SDK not found: $SDK_PATH"
SDK_PATH="$(cd "$SDK_PATH" && pwd -P)"

command -v nix >/dev/null 2>&1 || die "nix is not available"
command -v python3 >/dev/null 2>&1 || die "python3 is not available"
command -v curl >/dev/null 2>&1 || die "curl is not available"

if [ -z "$NIXPKGS_PATH" ]; then
  NIXPKGS_PATH="$(
    cd "$NIX_PREFIX_DIR"
    nix --extra-experimental-features 'nix-command flakes' eval --raw --impure \
      --expr '(builtins.getFlake (toString ./.)).inputs.nixpkgs.outPath'
  )"
  [ -n "$NIXPKGS_PATH" ] || die "could not resolve the locked nixpkgs path"
  if [ ! -d "$NIXPKGS_PATH" ]; then
    (cd "$NIX_PREFIX_DIR" && nix --extra-experimental-features 'nix-command flakes' eval --raw --impure \
      --expr "let f = builtins.getFlake (toString ./.); in f.inputs.nixpkgs.legacyPackages.${HOST_SYSTEM}.hello.name" >/dev/null)
  fi
fi
[ -d "$NIXPKGS_PATH" ] || die "nixpkgs source not found: $NIXPKGS_PATH"
NIXPKGS_PATH="$(cd "$NIXPKGS_PATH" && pwd -P)"

if [ -z "$QEMU_BIN" ]; then
  if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    QEMU_BIN="$(command -v qemu-system-aarch64)"
  else
    QEMU_STORE="$(nix --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths \
      "path:${NIX_PREFIX_DIR}#legacyPackages.${HOST_SYSTEM}.qemu")"
    QEMU_BIN="$QEMU_STORE/bin/qemu-system-aarch64"
  fi
fi
[ -x "$QEMU_BIN" ] || die "qemu-system-aarch64 not found: $QEMU_BIN"

mkdir -p "$VM_DIR"
ALPINE_NETBOOT="https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_VERSION}/releases/aarch64/netboot"
NIX_TARBALL_URL="https://releases.nixos.org/nix/nix-${NIX_VERSION}/nix-${NIX_VERSION}-aarch64-linux.tar.xz"

download() {
  local url="$1"
  local dest="$2"
  if [ ! -s "$dest" ]; then
    echo "Downloading $url"
    curl -fL --retry 3 --retry-delay 2 "$url" -o "$dest.tmp"
    mv "$dest.tmp" "$dest"
  fi
}

download "$ALPINE_NETBOOT/vmlinuz-virt" "$VM_DIR/vmlinuz-virt"
download "$ALPINE_NETBOOT/initramfs-virt" "$VM_DIR/initramfs-virt"
download "$NIX_TARBALL_URL" "$VM_DIR/nix-aarch64-linux.tar.xz"
download "https://raw.githubusercontent.com/autotools-mirror/config/948ae97ca5703224bd3eada06b7a69f40dd15a02/config.guess" \
  "$VM_DIR/config.guess-948ae97"
download "https://raw.githubusercontent.com/autotools-mirror/config/948ae97ca5703224bd3eada06b7a69f40dd15a02/config.sub" \
  "$VM_DIR/config.sub-948ae97"

VM_OUT="$VM_DIR/out"
rm -rf "$VM_OUT"
mkdir -p "$VM_OUT"
SERIAL_SOCK="$VM_DIR/serial.sock"
SERIAL_LOG="$VM_DIR/serial.log"
RC_FILE="$VM_DIR/vm-rc"
rm -f "$SERIAL_SOCK" "$SERIAL_LOG" "$RC_FILE"

# shellcheck disable=SC2054 # QEMU options contain commas inside single arguments.
QEMU_ARGS=(
  -M virt
  "${ACCEL_ARGS[@]}"
  -smp "$CPUS"
  -m "$MEMORY_MB"
  -kernel "$VM_DIR/vmlinuz-virt"
  -initrd "$VM_DIR/initramfs-virt"
  -append "console=ttyAMA0 ip=dhcp alpine_repo=https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_VERSION}/main modloop=${ALPINE_NETBOOT}/modloop-virt"
  -nic user,model=virtio-net-pci
  -virtfs "local,path=$VM_DIR,mount_tag=hostshare,security_model=none"
  -virtfs "local,path=$SDK_PATH,mount_tag=sdk,security_model=none,readonly=on"
  -virtfs "local,path=$NIX_PREFIX_DIR,mount_tag=nixprefix,security_model=none,readonly=on"
  -virtfs "local,path=$NIXPKGS_PATH,mount_tag=nixpkgs,security_model=none,readonly=on"
  -display none
  -monitor none
  -serial "unix:$SERIAL_SOCK,server=on,wait=off"
)

echo "VM cache: $VM_DIR"
echo "Output:   $OUT_DIR"
echo "Serial:   $SERIAL_LOG"

QEMU_PID=""
cleanup() {
  if [ -n "$QEMU_PID" ] && kill -0 "$QEMU_PID" 2>/dev/null; then
    kill "$QEMU_PID" 2>/dev/null || true
    wait "$QEMU_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

"$QEMU_BIN" "${QEMU_ARGS[@]}" >"$VM_DIR/qemu.log" 2>&1 &
QEMU_PID=$!

GUEST_ARGS="--nixpkgs /mnt/nixpkgs --sdk /mnt/sdk --out-dir /mnt/host/out --jobs $JOBS --tmpfs-size $TMPFS_SIZE"
if [ "$NIX_ONLY" -eq 1 ]; then
  GUEST_ARGS="$GUEST_ARGS --nix-only"
fi
if [ "$DRY_RUN" -eq 1 ]; then
  GUEST_ARGS="$GUEST_ARGS --dry-run"
fi
GUEST_CMD="mkdir -p /mnt/nixprefix /mnt/host /mnt/nixpkgs /mnt/sdk; modprobe 9pnet_virtio 2>/dev/null || true; modprobe 9p 2>/dev/null || true; mount -t 9p -o trans=virtio,version=9p2000.L,ro nixprefix /mnt/nixprefix; sh /mnt/nixprefix/scripts/build-ios-vm-guest.sh $GUEST_ARGS; echo IOS_VM_RC=\$?"

set +e
python3 - "$SERIAL_SOCK" "$SERIAL_LOG" "$GUEST_CMD" "$RC_FILE" <<'PY'
import os
import re
import socket
import sys
import time

sock_path, log_path, guest_cmd, rc_file = sys.argv[1:5]


def fail(message):
    print(f"Error: {message}", file=sys.stderr)
    raise SystemExit(1)


serial = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
deadline = time.time() + 60
while True:
    try:
        serial.connect(sock_path)
        break
    except OSError as exc:
        if os.path.exists(sock_path):
            try:
                serial = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                serial.connect(sock_path)
                break
            except OSError:
                pass
        if time.time() > deadline:
            fail(f"could not connect to VM serial socket: {exc}")
        time.sleep(0.2)
serial.settimeout(1.0)

log_file = open(log_path, "wb", buffering=0)
buffer = bytearray()


def read_until(pattern, timeout):
    regex = re.compile(pattern if isinstance(pattern, bytes) else pattern.encode())
    end = None if timeout is None else time.time() + timeout
    while True:
        match = regex.search(bytes(buffer))
        if match:
            return match
        if end is not None and time.time() > end:
            fail(f"timeout waiting for serial pattern: {pattern!r}")
        try:
            chunk = serial.recv(4096)
        except socket.timeout:
            continue
        if not chunk:
            fail("VM serial closed before the command finished")
        log_file.write(chunk)
        sys.stdout.buffer.write(chunk)
        sys.stdout.buffer.flush()
        buffer.extend(chunk)


read_until(rb"(?:login:|localhost:[^\r\n]*[#$]\s)", 180)
if re.search(rb"login:\s*$", bytes(buffer)):
    serial.sendall(b"root\n")
    read_until(rb"localhost:[^\r\n]*[#$]\s", 30)

serial.sendall(guest_cmd.encode() + b"\n")
match = read_until(rb"IOS_VM_RC=(\d+)", None)
guest_rc = int(match.group(1))
serial.sendall(b"poweroff -f\n")
time.sleep(1)
log_file.close()
serial.close()
with open(rc_file, "w", encoding="utf-8") as handle:
    handle.write(str(guest_rc))
PY
PY_RC=$?
set -e

if [ "$PY_RC" -ne 0 ] || [ ! -f "$RC_FILE" ]; then
  echo "VM wiring failed. QEMU log:" >&2
  tail -n 20 "$VM_DIR/qemu.log" >&2
  echo "Serial log: $SERIAL_LOG" >&2
  if [ -f "$SERIAL_LOG" ]; then tail -n 40 "$SERIAL_LOG" >&2; fi
  exit 1
fi
GUEST_RC="$(cat "$RC_FILE")"

if [ -n "$QEMU_PID" ]; then
  for _ in 1 2 3 4 5; do
    kill -0 "$QEMU_PID" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "$QEMU_PID" 2>/dev/null; then
    kill "$QEMU_PID" 2>/dev/null || true
  fi
  wait "$QEMU_PID" 2>/dev/null || true
  QEMU_PID=""
fi

mkdir -p "$OUT_DIR"
cp -a "$VM_OUT/." "$OUT_DIR/"
if [ "$GUEST_RC" -ne 0 ]; then
  echo "VM build failed with exit code $GUEST_RC." >&2
  if [ -f "$OUT_DIR/build.log" ]; then
    tail -n 40 "$OUT_DIR/build.log" >&2
  fi
  exit "$GUEST_RC"
fi

echo "VM build finished."
if [ -f "$OUT_DIR/nix-ios-jb-aarch64.tar.gz" ]; then
  echo "Payload: $OUT_DIR/nix-ios-jb-aarch64.tar.gz"
fi
echo "Log: $OUT_DIR/build.log"
