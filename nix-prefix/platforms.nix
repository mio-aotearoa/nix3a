# Target platform, Android Bionic C library, and single fixed Android CPU ISA
# definitions for nix-prefix (Termux / Android).
#
# Because a prefixed Nix store (/data/data/com.termux/files/nix/store) compiles
# the entire world from the ground up (dramforever Stage 1 -> Stage 2), Termux
# targets use:
#   1. Android's native Bionic C library everywhere (matching Termux's ABI,
#      Android 8+ seccomp syscall policy, /system/bin/linker64, and native
#      Android libs such as Vulkan, OpenGL ES, OpenSL ES, AAudio, and netd DNS).
#   2. One single fixed aarch64 ISA across the entire project: `armv8.2-a`.
#      - Runs on virtually every 64-bit Android phone in real-world use (2018-present):
#        Cortex-A55 mid-range phones, 2018-2022 flagships, all ARMv9 flagships,
#        and Qualcomm Snapdragon 8 Elite (Oryon V2, ARMv8.7-A without SVE2).
#      - Enables modern LSE atomics, RDMA, FP16, and CRC32 over 2011 armv8-a.
#      - Keeps one deterministic store-path hash per package so release tarballs,
#        GitHub Pages binary caches, and on-device builds all match.

{ lib }:

rec {
  # Single fixed Android aarch64 ISA for the entire project
  androidAarch64GccArch = "armv8.2-a";

  # Android Bionic architecture specs for Termux (one fixed ISA per arch)
  supportedArchs = {
    aarch64 = {
      name = "aarch64";
      system = "aarch64-linux";
      bionicConfig = "aarch64-unknown-linux-android";
      gccArch = androidAarch64GccArch;
      systemFeatures = [
        "gccarch-armv8-a"
        "gccarch-armv8.1-a"
        "gccarch-armv8.2-a"
      ];
    };
    armv7l = {
      name = "armv7l";
      system = "armv7l-linux";
      bionicConfig = "armv7a-unknown-linux-androideabi";
      gccArch = null;
      systemFeatures = [ "gccarch-armv7-a" ];
    };
    x86_64 = {
      name = "x86_64";
      system = "x86_64-linux";
      bionicConfig = "x86_64-unknown-linux-android";
      gccArch = "x86-64-v2";
      systemFeatures = [
        "gccarch-x86-64"
        "gccarch-x86-64-v2"
      ];
    };
    i686 = {
      name = "i686";
      system = "i686-linux";
      bionicConfig = "i686-unknown-linux-android";
      gccArch = null;
      systemFeatures = [ ];
    };
  };

  # Construct the fixed Bionic crossSystem attrset for a Termux architecture.
  mkTargetSystem =
    {
      arch ? "aarch64",
      androidSdkVersion ? "35",
      androidNdkVersion ? "27",
      # NDK r27 prebuilt Clang + Bionic sysroot avoids upstream LLVM 21
      # no-libc compiler-rt pthread.h bootstrap breakage on aarch64-android.
      useAndroidPrebuilt ? true,
    }:
    let
      archCfg =
        supportedArchs.${arch}
          or (throw "Unsupported arch '${arch}'. Supported: ${lib.concatStringsSep ", " (builtins.attrNames supportedArchs)}");
      gccAttr = lib.optionalAttrs (archCfg.gccArch != null) {
        gcc.arch = archCfg.gccArch;
      };
    in
    {
      config = archCfg.bionicConfig;
      inherit androidSdkVersion androidNdkVersion useAndroidPrebuilt;
      useLLVM = !useAndroidPrebuilt;
    }
    // gccAttr;

  # Instantiate Bionic nixpkgs for Termux using the project's fixed ISA.
  mkTermuxPkgs =
    {
      nixpkgs,
      localSystem ? builtins.currentSystem,
      arch ? "aarch64",
      androidSdkVersion ? "35",
      androidNdkVersion ? "27",
      # Google's prebuilt Android NDK ships x86_64-linux and darwin host binaries;
      # fall back to source-built LLVM (`useLLVM = true`) on aarch64-linux hosts.
      useAndroidPrebuilt ? lib.elem localSystem [
        "x86_64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ],
      overlays ? [ ],
      config ? { },
    }:
    let
      targetSystem = mkTargetSystem {
        inherit
          arch
          androidSdkVersion
          androidNdkVersion
          useAndroidPrebuilt
          ;
      };
      effectiveConfig =
        (lib.optionalAttrs useAndroidPrebuilt {
          allowUnfree = true;
        })
        // config;
    in
    import nixpkgs {
      inherit localSystem overlays;
      config = effectiveConfig;
      crossSystem = targetSystem;
    };

  # Target system for rootless iOS (/var/jb/nix) cross builds.
  # nixpkgs' lib.systems.examples.iphone64 has no uname.system (the uname
  # table lacks ios), which breaks packages such as tcl that read it.
  mkIosTargetSystem =
    { }:
    lib.systems.examples.iphone64
    // {
      uname = {
        system = "Darwin";
        processor = "arm64";
        release = null;
      };
    };

  # Instantiate an iOS cross package set (target arm64-apple-ios).
  # iosSdk is the store path of the imported iPhoneOS SDK. The host Nix
  # sandbox cannot read /Applications/Xcode.app, so import it first:
  #   ./ios/import-sdk.sh  (or nix store add .../iPhoneOS.sdk)
  mkIosPkgs =
    {
      nixpkgs,
      localSystem ? builtins.currentSystem,
      iosSdk,
      iosMinVersion ? "15.0",
      overlays ? [ ],
      config ? { },
    }:
    let
      targetSystem = mkIosTargetSystem { };
      realSdk = builtins.storePath iosSdk;
      base = import nixpkgs {
        system = localSystem;
        crossSystem = targetSystem;
        config.allowUnfree = true;
      };
      fakeXcode = base.runCommand "Xcode-iPhoneOS.app" { } ''
        mkdir -p $out/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs
        ln -s ${realSdk} $out/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk
      '';
      # Use the full platform path so clang detects the iPhoneOS sysroot.
      sdk = "${fakeXcode}/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk";
      iosOverlay =
        final: prev:
        let
          fixBash =
            drv:
            drv.overrideAttrs (old: {
              preConfigure = (old.preConfigure or "") + ''
                # iPhoneOS SDK does not declare getentropy; disable its detection.
                export ac_cv_func_getentropy=no
              '';
              configureFlags = (old.configureFlags or [ ]) ++ [ "ac_cv_func_getentropy=no" ];
              postPatch = (old.postPatch or "") + ''
                # autoconf only links the symbol and misses the missing declaration.
                substituteInPlace lib/sh/random.c --replace-fail "#if HAVE_GETENTROPY" "#if 0"
              '';
              env = (old.env or { }) // {
                # Bash's own fallback strchrnul is used; allow the SDK warning.
                NIX_CFLAGS_COMPILE = (old.env.NIX_CFLAGS_COMPILE or "") + " -Wno-error=unguarded-availability-new";
              };
            });
        in
        {
          # Only replace the iOS SDK provider. Host build tools keep the default
          # Darwin xcode/apple-sdk hashes and hit the binary cache.
          darwin = prev.darwin.overrideScope (
            dfinal: dprev: {
              iosSdkPkgs = dprev.iosSdkPkgs.override {
                xcode = fakeXcode;
              };
            }
          );
        }
        # Apply remaining iOS fixes only to the target package set.
        // lib.optionalAttrs (prev.stdenv.hostPlatform.isiOS or false) {
          # bdwgc configure.ac only recognizes *-*-ios* as Darwin when patched.
          boehmgc = prev.boehmgc.overrideAttrs (old: {
            postPatch = (old.postPatch or "") + ''
              substituteInPlace configure.ac --replace '*-*-darwin*' '*-*-darwin* | *-*-ios*'
            '';
          });
          # sljit's iOS Apple JIT path does not define SLJIT_UPDATE_WX_FLAGS.
          pcre2 = prev.pcre2.overrideAttrs (old: {
            configureFlags = map (f: if f == "--enable-jit=auto" then "--enable-jit=no" else f) (
              old.configureFlags or [ ]
            );
          });
          bash = fixBash prev.bash;
          # Nix uses bashNonInteractive for its build/runtime shell.
          bashNonInteractive = fixBash prev.bashNonInteractive;
          # useiOSPrebuilt sets ncurses to null, but the SDK has no curses
          # headers. Build ncurses for iOS so readline and bash can use it.
          ncurses =
            (prev.callPackage "${nixpkgs}/pkgs/development/libraries/ncurses" { enableStatic = true; })
            .overrideAttrs
              (old: {
                postPatch = (old.postPatch or "") + ''
                  substituteInPlace ncurses/tinfo/lib_baudrate.c --replace-fail "defined(__APPLE__)" "0"
                  # iOS marks system() unavailable; these test/prog uses are optional.
                  substituteInPlace progs/reset_cmd.c --replace-fail "system(init_prog)" "-1"
                  substituteInPlace test/filter.c --replace-fail "IGNORE_RC(system(buffer));" "IGNORE_RC(-1);"
                  substituteInPlace test/redraw.c --replace-fail 'IGNORE_RC(system("date"));' "IGNORE_RC(-1);"
                  substituteInPlace test/ncurses.c --replace-fail 'system("cmd.exe");' "(void)0;" --replace-fail 'IGNORE_RC(system("sh"));' "IGNORE_RC(-1);"
                '';
              });
        };
      effectiveConfig = {
        allowUnfree = true;
        # Linux build hosts can cross-build iOS packages, even where Darwin
        # meta marks packages as unsupported on the Linux build host.
        allowUnsupportedSystem = base.stdenv.buildPlatform.isLinux;
        replaceCrossStdenv =
          { buildPackages, baseStdenv }:
          let
            bintools = baseStdenv.cc.bintools;
            # clang looks for `ld` in -B paths. Point it at the iOS cctools ld.
            ldBin = buildPackages.runCommand "ios-ld-bin" { } ''
              mkdir -p $out/bin
              ln -s ${bintools}/bin/arm64-apple-ios-ld $out/bin/ld
            '';
            iosClang = buildPackages.wrapCCWith {
              cc = baseStdenv.cc.cc;
              inherit bintools;
              libc = baseStdenv.cc.libc;
              extraPackages = [ "${sdk}/System" ];
              extraBuildCommands = ''
                echo "-B${ldBin}/bin" >> $out/nix-support/cc-cflags
                echo "-isysroot ${sdk}" >> $out/nix-support/cc-cflags
                echo "-miphoneos-version-min=${iosMinVersion}" >> $out/nix-support/cc-cflags
                echo "-Werror=unguarded-availability-new" >> $out/nix-support/cc-cflags
                echo "-isystem ${sdk}/usr/include/c++/v1" >> $out/nix-support/cc-cflags
              '';
            };
          in
          baseStdenv.override {
            cc = iosClang;
            extraBuildInputs = [ ];
          };
      }
      // config;
    in
    import nixpkgs {
      system = localSystem;
      crossSystem = targetSystem;
      config = effectiveConfig;
      overlays = [ iosOverlay ] ++ overlays;
    };
}
