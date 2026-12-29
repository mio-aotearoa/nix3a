#!/usr/bin/env bash
# Import the host iPhoneOS SDK into a Nix store and print its store path.
#
# The Nix sandbox cannot read /Applications/Xcode.app. Import the SDK first,
# then pass the printed path to mkIosPkgs.iosSdk or build-ios-stage2.sh.

set -euo pipefail

STORE_URI=""
SDK_PATH=""

usage() {
  cat <<'EOF'
Usage: import-sdk.sh [options]

Options:
  --store URI       Import into this Nix store URI (default: host store).
  --sdk PATH        Use this iPhoneOS.sdk path instead of xcrun.
  --help            Show this help.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --store)
      [ "$#" -ge 2 ] || {
        echo "Error: --store needs an argument" >&2
        exit 2
      }
      STORE_URI="$2"
      shift 2
      ;;
    --sdk)
      [ "$#" -ge 2 ] || {
        echo "Error: --sdk needs an argument" >&2
        exit 2
      }
      SDK_PATH="$2"
      shift 2
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [ -z "$SDK_PATH" ]; then
  if command -v xcrun >/dev/null 2>&1; then
    SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
  fi
fi

if [ -z "$SDK_PATH" ]; then
  SDK_PATH="/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
fi

[ -d "$SDK_PATH" ] || {
  echo "Error: iPhoneOS SDK not found: $SDK_PATH" >&2
  exit 1
}

if [ -n "$STORE_URI" ]; then
  nix --extra-experimental-features 'nix-command' --store "$STORE_URI" store add "$SDK_PATH"
else
  nix --extra-experimental-features 'nix-command' store add "$SDK_PATH"
fi
