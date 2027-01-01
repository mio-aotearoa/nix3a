# Experimental Stage-1 -> Stage-2 bootstrap work for rootless jailbroken iOS (/var/jb/nix)
#
# Architecture: https://dram.page/p/bootstrapping-nix/
#
# Parallel to ../bootstrap.nix (Termux / Android Bionic), with ZERO path-replacing hacks
# (no install_name_tool / Mach-O rewriting):
#   - Store lives at /var/jb/nix (SSV makes /nix on / impossible)
#   - Flavor 1 (`nixStage1`): host Nix compiled with store-dir=/var/jb/nix/store
#   - Flavor 2 (`installer`): requires a real iOS closure built with builtins.storeDir == "/var/jb/nix/store"
#   - Host: aarch64-darwin (Apple Silicon Mac) or aarch64-linux; target: iOS Darwin (iphone64)
#
# nixpkgs' own iphone64 stdenv cannot build ordinary packages. Pass `iosSdk` (see
# ios/import-sdk.sh) to use platforms.mkIosPkgs instead; `installer` and
# `nixBootIos` throw without it. Payloads must pass ios/validate-payload.sh.
#
# Usage (on an aarch64 Mac or Linux host, via the flake — do not rely on NIX_PATH / <nixpkgs>):
#   nix build path:.#ios-nix-stage1
#   ./scripts/build-ios-stage2.sh   # Stage 2, in a store at /var/jb/nix/store

{
  pkgs ? throw "ios/bootstrap.nix: pass pkgs from a flake input (see flake.nix)",
  iosSdk ? null,
  nixpkgs ? null,
  jbPrefix ? "/var/jb",
  nixPrefix ? "${jbPrefix}/nix",
}:

# Host can be an Apple Silicon Mac or an aarch64 Linux builder; device target is iOS Darwin (see iosPkgs).
assert
  pkgs.stdenv.hostPlatform.system == "aarch64-darwin"
  || pkgs.stdenv.hostPlatform.system == "aarch64-linux"
  || throw "ios/bootstrap.nix must be built on aarch64-darwin or aarch64-linux";

with pkgs;

let
  storeDir = "${nixPrefix}/store";
  localStateDir = "${nixPrefix}/var";
  stateDir = "${nixPrefix}/var/nix";
  logDir = "${nixPrefix}/var/log/nix";
  sysConfDir = "${nixPrefix}/etc";
  confDir = "${nixPrefix}/etc/nix";

  platforms = import ../platforms.nix { inherit (pkgs) lib; };
  # Device target (iOS Darwin — not macOS aarch64-darwin). Pass iosSdk as the
  # store path of the imported iPhoneOS SDK to use the fixed iOS cross stdenv.
  iosPkgs =
    if iosSdk == null then
      pkgs.pkgsCross.iphone64
    else
      platforms.mkIosPkgs {
        nixpkgs =
          if nixpkgs != null then
            nixpkgs
          else
            throw "ios/bootstrap.nix: pass nixpkgs (nixpkgs.outPath) when iosSdk is set";
        localSystem = pkgs.stdenv.hostPlatform.system;
        inherit iosSdk;
      };

  mkNixBoot =
    targetPkgs:
    let
      nixComponents = targetPkgs.nixVersions.nixComponents_2_34;
      # Modular nix: nix-store defines store-dir/localstatedir/log-dir/sysconfdir;
      # nix (CLI) asserts its localstatedir matches nix-store's pkg-config localstatedir.
      nixComponentsWithCustomPaths = nixComponents.overrideAllMesonComponents (
        _final: prev: {
          mesonFlags =
            (prev.mesonFlags or [ ])
            ++ targetPkgs.lib.optionals ((prev.pname or "") == "nix-store") [
              (targetPkgs.lib.mesonOption "store-dir" storeDir)
              (targetPkgs.lib.mesonOption "localstatedir" localStateDir)
              (targetPkgs.lib.mesonOption "log-dir" logDir)
              (targetPkgs.lib.mesonOption "sysconfdir" sysConfDir)
            ]
            ++ targetPkgs.lib.optionals ((prev.pname or "") == "nix") [
              (targetPkgs.lib.mesonOption "localstatedir" localStateDir)
              (targetPkgs.lib.mesonOption "sysconfdir" sysConfDir)
            ];
        }
      );
    in
    # nix-everything pulls store tests that assume /nix/store; use the CLI package.
    nixComponentsWithCustomPaths.nix-cli;

  # Flavor 1 (Stage 1) host Nix driver with the target prefix baked in.
  nixStage1 = mkNixBoot pkgs;
  nixBoot = nixStage1;

  # Flavor 2 target Nix. Accessing this requires iosSdk.
  nixBootIos =
    if iosSdk == null then
      throw "ios/bootstrap.nix: set iosSdk to build the prefixed iOS Nix closure"
    else
      mkNixBoot iosPkgs;

  hostClosure = pkgs.closureInfo {
    rootPaths = [
      nixBoot
      pkgs.bashInteractive
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
      pkgs.gnused
      pkgs.gawk
      pkgs.gnutar
      pkgs.gzip
      pkgs.xz
      pkgs.bzip2
      pkgs.curl
      pkgs.cacert
      pkgs.file
    ];
  };

  iosNixClosure =
    if iosSdk == null then
      throw "ios/bootstrap.nix: set iosSdk to build the prefixed iOS Nix closure"
    else
      iosPkgs.closureInfo {
        rootPaths = [
          nixBootIos
          iosPkgs.bashInteractive
          iosPkgs.coreutils
          iosPkgs.findutils
          iosPkgs.gnugrep
          iosPkgs.gnused
          iosPkgs.gawk
          iosPkgs.gnutar
          iosPkgs.gzip
          iosPkgs.xz
          iosPkgs.bzip2
          iosPkgs.curl
          iosPkgs.cacert
          iosPkgs.file
        ];
      };

  # Keep the old attr for callers that only inspect the host closure.
  nixClosure = if iosSdk == null then hostClosure else iosNixClosure;

  installerScript = pkgs.writeScript "install.sh" ''
    #!/bin/sh
    set -eu
    SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
    exec "$SCRIPT_DIR/install-payload.sh" --payload-dir "$SCRIPT_DIR"
  '';

  envScript = pkgs.writeText "ios-nix-env.sh" (builtins.readFile ./ios-nix-env.sh);

  # Device payload builder. It refuses at build time unless the current store
  # prefix matches the configured prefix, and packages the iOS Mach-O closure.
  installer =
    if iosSdk == null then
      throw "ios/bootstrap.nix: set iosSdk to build the device payload (run ios/import-sdk.sh first)"
    else
      pkgs.stdenv.mkDerivation {
        name = "nix-ios-jb-installer";
        nativeBuildInputs = with pkgs.buildPackages; [
          gnutar
          gzip
          coreutils
          file
          darwin.cctools
        ];

        buildCommand = ''
          if [ "${builtins.storeDir}" != "${storeDir}" ]; then
            echo "Pure Stage-2 iOS bootstrap requires builtins.storeDir == ${storeDir}," >&2
            echo "but the current store is ${builtins.storeDir}." >&2
            echo "Build with: ./scripts/build-ios-stage2.sh (or a prefixed --store with store=${storeDir})" >&2
            exit 1
          fi

          mkdir -p $out/tarball/store
          cd $out/tarball

          echo "Copying candidate store paths (${storeDir})..."
          while IFS= read -r path; do
            [ -n "$path" ] || continue
            storePath=$(basename "$path")
            cp -a "$path" "store/$storePath"
          done < ${iosNixClosure}/store-paths

          cp ${iosNixClosure}/registration registration
          cp ${installerScript} install.sh
          cp ${./install-payload.sh} install-payload.sh
          cp ${./sign-store.sh} sign-store.sh
          cp ${./validate-payload.sh} validate-payload.sh
          chmod +x install.sh install-payload.sh sign-store.sh
          cp ${envScript} ios-nix-env.sh

          cat > README.txt << EOF
          Nix payload for rootless jailbroken iOS
          ========================================

          Layout:
            Store:  ${storeDir}
            State:  ${stateDir}
            Log:    ${logDir}
            Config: ${confDir}

          Platform notes:
            - Host build: aarch64-darwin or aarch64-linux
            - Device target: iOS Darwin (arm64-apple-ios)
            - /nix on system root is impossible under SSV; use ${nixPrefix}
            - allow-symlinked-store required because /var/jb is a symlink
            - Ad-hoc codesign + entitlements required on device

          Installation:
            1. Copy/extract this tarball onto the device (SSH)
            2. Run: ./install.sh
            3. source ${confDir}/ios-nix-env.sh

          The archive contains an arm64 iOS Mach-O closure. It must pass
          ios/validate-payload.sh (and --require-signature for release) before use.
          EOF

          cd $out
          echo "Creating tarball..."
          tar -czf nix-ios-jb-aarch64.tar.gz tarball/
          ln -s nix-ios-jb-aarch64.tar.gz tarball.tar.gz
          ls -lh nix-ios-jb-aarch64.tar.gz

          # Reject host macOS binaries and non-prefixed store paths.
          ${pkgs.runtimeShell} ${./validate-payload.sh} --store-dir ${storeDir} nix-ios-jb-aarch64.tar.gz
        '';
      };

in
{
  # Host Stage-1 Nix driver configured for the target prefix.
  # Use scripts/build-ios-stage2.sh for the prefixed iOS Stage-2 payload.
  default = nixStage1;

  inherit
    nixStage1
    nixBoot
    nixBootIos
    installer
    nixClosure
    hostClosure
    iosNixClosure
    iosPkgs
    mkNixBoot
    ;
  inherit
    jbPrefix
    nixPrefix
    storeDir
    stateDir
    logDir
    confDir
    ;

  # Prefixed iOS Nix and installer require iosSdk and a matching --store
  # (see ios/import-sdk.sh and scripts/build-ios-stage2.sh).
}
