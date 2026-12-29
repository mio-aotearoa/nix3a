#!/bin/sh
# Guest-side helper. Runs inside the Alpine aarch64 VM.
# It mounts the shared folders, installs Nix, imports the SDK/files, and runs
# build-ios-stage2.sh for the /var/jb/nix/store prefixed target.

set -eu

NIXPKGS=/mnt/nixpkgs
SDK=/mnt/sdk
OUT_DIR=/mnt/host/out
PREFIX=/var/jb
JOBS=4
TMPFS_SIZE=14G
NIX_ONLY=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: build-ios-vm-guest.sh [options]

Options:
  --nixpkgs DIR    Mounted nixpkgs tree (default: /mnt/nixpkgs).
  --sdk DIR        Mounted iPhoneOS SDK (default: /mnt/sdk).
  --out-dir DIR    Shared output directory (default: /mnt/host/out).
  --jobs N         Nix max-jobs and cores (default: 4).
  --tmpfs-size SZ  Size for the VM root tmpfs (default: 14G).
  --nix-only       Build only the Nix package.
  --dry-run        Show the build plan without building.
  --help           Show this help.
EOF
}

die() {
  echo "Error: $*" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --nixpkgs)
      [ "$#" -ge 2 ] || die "--nixpkgs needs an argument"
      NIXPKGS="$2"
      shift 2
      ;;
    --sdk)
      [ "$#" -ge 2 ] || die "--sdk needs an argument"
      SDK="$2"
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

case "$JOBS" in
  ''|*[!0-9]*|0) die "--jobs must be a positive integer" ;;
esac

mkdir -p /mnt/host /mnt/nixpkgs /mnt/sdk
modprobe 9pnet_virtio 2>/dev/null || true
modprobe 9p 2>/dev/null || true

# /mnt/nixprefix is mounted by the host command before this script starts.
mount -t 9p -o trans=virtio,version=9p2000.L hostshare /mnt/host
mount -t 9p -o trans=virtio,version=9p2000.L,ro nixpkgs /mnt/nixpkgs
mount -t 9p -o trans=virtio,version=9p2000.L,ro sdk /mnt/sdk

[ -d "$NIXPKGS" ] || die "nixpkgs not found at $NIXPKGS"
[ -d "$SDK" ] || die "SDK not found at $SDK"

echo "==> VM build setup"
uname -a
mount -o remount,size="$TMPFS_SIZE" / 2>/dev/null || true
df -h / || true

if ! command -v bash >/dev/null 2>&1 || ! /usr/bin/cp --version >/dev/null 2>&1; then
  echo "==> Installing bash and coreutils"
  apk add --no-cache bash coreutils
fi

mkdir -p /tmp/nix-conf /tmp/nix-state /tmp/nix-log
cat > /tmp/nix-conf/nix.conf <<EOF
experimental-features = nix-command flakes
build-users-group =
sandbox = false
max-jobs = $JOBS
cores = $JOBS
EOF
export NIX_CONF_DIR=/tmp/nix-conf
unset NIX_CONFIG 2>/dev/null || true

NIX_DIR="$(find /nix/store -maxdepth 1 -type d -name '*-nix-2.34.9' 2>/dev/null | head -n 1 || true)"
if [ -z "$NIX_DIR" ]; then
  echo "==> Installing Nix"
  mkdir -p /nix
  chmod 0755 /nix
  rm -rf /tmp/nix-install
  mkdir -p /tmp/nix-install
  tar -xf /mnt/host/nix-aarch64-linux.tar.xz -C /tmp/nix-install
  (
    cd /tmp/nix-install/nix-2.34.9-aarch64-linux
    USER=root HOME=/root ./install --no-daemon --yes --no-channel-add --no-modify-profile
  )
  NIX_DIR="$(find /nix/store -maxdepth 1 -type d -name '*-nix-2.34.9' 2>/dev/null | head -n 1 || true)"
fi
[ -n "$NIX_DIR" ] || die "Nix installation failed"
NIX_BIN="$NIX_DIR/bin"
export PATH="$NIX_BIN:$PATH"
export NIX_STATE_DIR=/tmp/nix-state
export NIX_LOG_DIR=/tmp/nix-log
export NIXPKGS_PATH="$NIXPKGS"

STORE_DIR="$PREFIX/nix/store"
STATE_DIR="$PREFIX/nix/var/nix"
LOG_DIR="$PREFIX/nix/var/log/nix"
STORE_URI="local?store=$STORE_DIR&state=$STATE_DIR&log=$LOG_DIR"
mkdir -p "$STORE_DIR" "$STATE_DIR" "$LOG_DIR"

# The GNU Savannah server can return 502. Import the same files from the
# GitHub mirror as fixed-output paths when available.
for fixed in /mnt/host/config.guess-948ae97 /mnt/host/config.sub-948ae97; do
  if [ -f "$fixed" ]; then
    "$NIX_BIN/nix-store" --store "$STORE_URI" --add-fixed sha256 "$fixed" >/dev/null
  fi
done

mkdir -p "$OUT_DIR"
set -- --prefix "$PREFIX" --sdk-source "$SDK" --out-dir "$OUT_DIR"
if [ "$NIX_ONLY" -eq 1 ]; then
  set -- "$@" --nix-only
fi
if [ "$DRY_RUN" -eq 1 ]; then
  set -- "$@" --dry-run
fi

echo "==> Starting build-ios-stage2.sh"
set +e
/mnt/nixprefix/scripts/build-ios-stage2.sh "$@" > "$OUT_DIR/console.log" 2>&1
RC=$?
set -e
echo "==> Build exit code: $RC"
if [ -f "$OUT_DIR/build.log" ]; then
  echo "==> Last log lines"
  tail -n 20 "$OUT_DIR/build.log" || true
fi
exit "$RC"
