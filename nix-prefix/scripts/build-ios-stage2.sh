#!/usr/bin/env bash
# Build the rootless-iOS prefixed Stage-2 closure for /var/jb/nix/store.
#
# Every target package is cross-built for arm64-apple-ios with the iPhoneOS SDK
# and builtins.storeDir set to the target store prefix. This is a world rebuild:
# the custom store prefix cannot use cache.nixos.org.
#
# Usage:
#   ./scripts/build-ios-stage2.sh
#   ./scripts/build-ios-stage2.sh --prefix /private/tmp/ios-jb   # test prefix
#   ./scripts/build-ios-stage2.sh --nix-only                    # Nix closure only

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NIX_PREFIX_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
JB_PREFIX="/var/jb"
NIX_PREFIX_PATH=""
SDK_STORE_PATH="${NIX_IOS_SDK_STORE_PATH:-}"
IOS_SDK_PATH="${IOS_SDK_PATH:-}"
NIX_ONLY=0
DRY_RUN=0
OUT_DIR="$PWD/result/ios-stage2"

usage() {
  cat <<'EOF'
Usage: build-ios-stage2.sh [options]

Options:
  --prefix DIR      Build for DIR/nix/store instead of /var/jb/nix/store.
  --sdk-store PATH  SDK store path inside the target store.
  --sdk-source PATH Source iPhoneOS.sdk path to import if needed.
  --nix-only        Build only the target Nix package, not the installer payload.
  --dry-run         Evaluate and show the build plan without building.
  --out-dir DIR     Output directory (default: ./result/ios-stage2).
  --help            Show this help.

Environment:
  NIX_IOS_SDK_STORE_PATH  Imported SDK store path (host or target store).
  IOS_SDK_PATH            Host iPhoneOS.sdk directory.
EOF
}

die() {
  echo "Error: $*" >&2
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --prefix)
      [ "$#" -ge 2 ] || die "--prefix needs an argument"
      JB_PREFIX="${2%/}"
      shift 2
      ;;
    --sdk-store)
      [ "$#" -ge 2 ] || die "--sdk-store needs an argument"
      SDK_STORE_PATH="$2"
      shift 2
      ;;
    --sdk-source)
      [ "$#" -ge 2 ] || die "--sdk-source needs an argument"
      IOS_SDK_PATH="$2"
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
    --out-dir)
      [ "$#" -ge 2 ] || die "--out-dir needs an argument"
      OUT_DIR="$2"
      shift 2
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

[ -n "$JB_PREFIX" ] || die "--prefix must not be empty"
NIX_PREFIX_PATH="${JB_PREFIX}/nix"
STORE_DIR="${NIX_PREFIX_PATH}/store"
STATE_DIR="${NIX_PREFIX_PATH}/var/nix"
LOG_DIR="${NIX_PREFIX_PATH}/var/log/nix"
STORE_URI="local?store=${STORE_DIR}&state=${STATE_DIR}&log=${LOG_DIR}"

# The target store must be writable at its logical path. macOS Nix rejects
# building with a diverted store (storeDir != realStoreDir).
if ! mkdir -p "$STORE_DIR" "$STATE_DIR" "$LOG_DIR" 2>/dev/null; then
  echo "Error: cannot create the target store at $STORE_DIR" >&2
  if [ "$(uname -s)" = "Darwin" ] && [ "$JB_PREFIX" = "/var/jb" ]; then
    echo "macOS Nix cannot build a diverted store." >&2
    echo "Create the prefix once, for example:" >&2
    echo "  sudo mkdir -p /var/jb && sudo chown \"$(id -un):$(id -gn)\" /var/jb" >&2
    echo "Or test with another prefix:" >&2
    echo "  $0 --prefix /private/tmp/ios-jb" >&2
  fi
  exit 1
fi

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    HOST_SYSTEM="aarch64-darwin"
    ;;
  Darwin-x86_64)
    HOST_SYSTEM="x86_64-darwin"
    ;;
  Linux-x86_64)
    HOST_SYSTEM="x86_64-linux"
    ;;
  Linux-aarch64|Linux-arm64)
    HOST_SYSTEM="aarch64-linux"
    ;;
  *)
    die "unsupported build host: $(uname -s)-$(uname -m)"
    ;;
esac

command -v nix >/dev/null 2>&1 || die "nix is not available"
command -v nix-instantiate >/dev/null 2>&1 || die "nix-instantiate is not available"

ALLOW_UNSUPPORTED=false
case "$HOST_SYSTEM" in
  *-linux) ALLOW_UNSUPPORTED=true ;;
esac

if [ -z "${NIXPKGS_PATH:-}" ]; then
  NIXPKGS_PATH="$(
    cd "$NIX_PREFIX_DIR"
    nix --extra-experimental-features 'nix-command flakes' eval --raw --impure \
      --expr '(builtins.getFlake (toString ./.)).inputs.nixpkgs.outPath'
  )"
  [ -n "$NIXPKGS_PATH" ] || die "could not resolve the locked nixpkgs path"
  if [ ! -d "$NIXPKGS_PATH" ]; then
    # Force Nix to materialize lazy flake inputs before using the path.
    (cd "$NIX_PREFIX_DIR" && nix --extra-experimental-features 'nix-command flakes' eval --raw --impure \
      --expr "let f = builtins.getFlake (toString ./.); in f.inputs.nixpkgs.legacyPackages.${HOST_SYSTEM}.hello.name" >/dev/null)
  fi
fi
[ -d "$NIXPKGS_PATH" ] || die "nixpkgs source not found: $NIXPKGS_PATH"

import_sdk() {
  local source="$1"
  nix --extra-experimental-features 'nix-command' --store "$STORE_URI" \
    store add "$source"
}

if [ -z "$SDK_STORE_PATH" ]; then
  if [ -z "$IOS_SDK_PATH" ]; then
    if command -v xcrun >/dev/null 2>&1; then
      IOS_SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
    fi
  fi
  if [ -z "$IOS_SDK_PATH" ]; then
    IOS_SDK_PATH="/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
  fi
  [ -d "$IOS_SDK_PATH" ] || die "iPhoneOS SDK not found: $IOS_SDK_PATH"
  SDK_STORE_PATH="$(import_sdk "$IOS_SDK_PATH")"
else
  case "$SDK_STORE_PATH" in
    "${STORE_DIR}"/*)
      ;;
    *)
      [ -d "$SDK_STORE_PATH" ] || die "SDK path not found: $SDK_STORE_PATH"
      SDK_STORE_PATH="$(import_sdk "$SDK_STORE_PATH")"
      ;;
  esac
fi

echo "Target host:   $HOST_SYSTEM"
echo "Target store:  $STORE_DIR"
echo "SDK store path: $SDK_STORE_PATH"

if [ "$NIX_ONLY" -eq 1 ]; then
  RESULT_EXPR="b.nixBootIos"
else
  RESULT_EXPR="b.installer"
fi

BUILD_EXPR="let
  pkgs = import \"${NIXPKGS_PATH}\" {
    system = \"${HOST_SYSTEM}\";
    config.allowUnfree = true;
    config.allowUnsupportedSystem = ${ALLOW_UNSUPPORTED};
  };
  b = import \"${NIX_PREFIX_DIR}/ios/bootstrap.nix\" {
    inherit pkgs;
    nixpkgs = \"${NIXPKGS_PATH}\";
    iosSdk = \"${SDK_STORE_PATH}\";
    jbPrefix = \"${JB_PREFIX}\";
    nixPrefix = \"${NIX_PREFIX_PATH}\";
  };
in ${RESULT_EXPR}"

mkdir -p "$OUT_DIR"
BUILD_LOG="$OUT_DIR/build.log"
OUT_LINK="$OUT_DIR/result"
rm -f "$OUT_LINK"

NIX_BUILD_ARGS=(
  --store "$STORE_URI"
  --option substituters ""
  --option hashed-mirrors "https://tarballs.nixos.org"
  -o "$OUT_LINK"
  -E "$BUILD_EXPR"
)
if [ "$DRY_RUN" -eq 1 ]; then
  NIX_BUILD_ARGS+=(--dry-run)
fi

set +e
nix-build "${NIX_BUILD_ARGS[@]}" 2>&1 | tee "$BUILD_LOG"
BUILD_RC="${PIPESTATUS[0]}"
set -e

if [ "$BUILD_RC" -ne 0 ]; then
  echo "Build failed. Log: $BUILD_LOG" >&2
  exit "$BUILD_RC"
fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo "Dry run complete. Log: $BUILD_LOG"
  exit 0
fi

RESULT_DIR="$(readlink -f "$OUT_LINK")"
echo "Result: $RESULT_DIR"

if [ "$NIX_ONLY" -eq 1 ]; then
  exit 0
fi

TARBALL="$(find -L "$RESULT_DIR" -maxdepth 1 -name 'nix-ios-jb-*.tar.gz' -type f | head -n 1)"
if [ -z "$TARBALL" ]; then
  die "installer tarball not found in $RESULT_DIR"
fi

cp -f "$TARBALL" "$OUT_DIR/"
echo "Payload: $OUT_DIR/$(basename "$TARBALL")"
