{
  description = "NixOS userland (sixos or plain) as an application on Switch 2, Android, iOS and Windows";

  nixConfig = {
    extra-substituters = [ "https://nix3a.cachix.org" ];
    extra-trusted-public-keys = [
      "nix3a.cachix.org-1:w5ez9hEk6ca+jySgA9Rwb95Y6ffjJ7j9nsvarwyeVWc="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Codeberg inputs are archive tarballs, not git+://: Codeberg's git endpoint
    # often returns 504 and then CI cannot evaluate at all, while the archive
    # download works and its narHash lets Nix reuse a cached copy.
    sixos = {
      url = "https://codeberg.org/amjoseph/sixos/archive/fd7259a6c736e0b21a90be79c89be9a3a093ccf9.tar.gz";
      flake = false;
    };
    infuse = {
      url = "https://codeberg.org/amjoseph/infuse.nix/archive/fb79a7663a229c41400256359882261fc23f001a.tar.gz";
      flake = false;
    };

    # Upstream sources we patch with `applyPatches` (see sources.nix).
    # Switch 2 launcher (NX2PC 0.5.5, formerly NX2Linux) and the LKL kernel it pins.
    nx2linux = {
      url = "github:EreCore/NX2PC/7f26302945a8763e6ae282cb877c74cedbfb809d";
      flake = false;
    };
    # The kernel archives have hit GitHub API rate limits in CI.
    lkl = {
      url = "git+https://github.com/lkl/linux?rev=642b93a78e92460fa95bb9fab0c9ed9565f3173d&shallow=1";
      flake = false;
    };
    # Android: Termux's terminal app, and gVisor Everywhere to sandbox the guest.
    termux-app = {
      url = "github:termux/termux-app/e61a5bec9cb0a4b69476c35d08381a3ab94c6c4d";
      flake = false;
    };
    gvx = {
      url = "github:gfire-sigs/gvx/1e186b77fe9e4375ffefc3c534677858f70864b8";
      flake = false;
    };
    # Termux plugins that are merged into the one Android app (sources.nix).
    # Termux:X11 carries the X.Org sources as submodules.
    termux-api = {
      url = "github:termux/termux-api/2264c0bd79668ab493f967f904ac4741b9c8b829";
      flake = false;
    };
    termux-api-package = {
      url = "github:termux/termux-api-package/24e3583e6da0eab596a072f384630f58a9ea2278";
      flake = false;
    };
    termux-gui = {
      url = "github:termux/termux-gui/be24a5f34681096a788a6b0559caf833f87bd691";
      flake = false;
    };
    termux-x11 = {
      url = "git+https://github.com/termux/termux-x11?submodules=1&rev=f99edf47294df6de78e7ae663c27aa76a35c590a";
      flake = false;
    };
    # iOS: LinuxRunner (ARM64 userspace interpreter, no kernel) and Kernarium
    # (User-mode Linux kernel + userspace interpreter).
    linuxrunner = {
      url = "github:mxhm11cr/LinuxRunner/f97a5264a55344002222c26d5fa8732aac3c6f6c";
      flake = false;
    };
    # LinuxRunner pins these as Git submodules; fetch only the checked-out
    # trees so the multi-million-object Linux history is not part of the input.
    linuxrunner-glslang = {
      url = "github:KhronosGroup/glslang/a57276bf558f5cf94d3a9854ebdf5a2236849a5a";
      flake = false;
    };
    linuxrunner-libapps = {
      url = "github:ish-app/libapps/b8cacae35e5b11d64bb736a053921c16ca7faf9e";
      flake = false;
    };
    linuxrunner-libarchive = {
      url = "github:libarchive/libarchive/fc6563f5130d8a7ee1fc27c0e55baef35119f26c";
      flake = false;
    };
    # Fetch the kernel over Git for the same reason as LKL.
    linuxrunner-linux = {
      url = "git+https://github.com/ish-app/linux?rev=8ec9bf17f89c6dba818f3ed2427de4223e78644a&shallow=1";
      flake = false;
    };
    linuxrunner-spirv-cross = {
      url = "github:KhronosGroup/SPIRV-Cross/2c32b6bf86f3c4a5539aa1f0bacbd59fe61759cf";
      flake = false;
    };
    kernarium = {
      url = "github:imxieyi/Kernarium/4c56c337e5f5ab658e9fe49706e817cba2ffb61d";
      flake = false;
    };
    # Android backend: Nix in the app home without root, userns or proot.
    # Rootless own-app id n.n3a keeps /data/data/... paths short enough to patch;
    # gvx uses nix3a.gvx and prefix uses nix3a.prefix (separate APKs).
    nix-rootless.url = "git+https://tangled.org/superkenvery.tngl.sh/nix-rootless?rev=88d1e003f725268ac7e1f234089c65de3790ad0d";
    # Prefixed-store tracks that rebuild the world (Bionic Termux + rootless iOS).
    # Developed in this repository (nix-prefix/), not fetched from elsewhere.
    nix-prefix = {
      url = "path:./nix-prefix";
      inputs.home-manager.follows = "home-manager";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      sixos,
      infuse,
      nx2linux,
      lkl,
      termux-app,
      gvx,
      termux-api,
      termux-api-package,
      termux-gui,
      termux-x11,
      linuxrunner,
      linuxrunner-glslang,
      linuxrunner-libapps,
      linuxrunner-libarchive,
      linuxrunner-linux,
      linuxrunner-spirv-cross,
      kernarium,
      nix-rootless,
      nix-prefix,
    }@inputs:
    let
      lib = nixpkgs.lib;

      # Systems we can build on. Guests are aarch64, except windows-amd64 and the
      # local run-guest-dir / test-init helpers, which use the host's CPU.
      hostSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forHosts = f: lib.genAttrs hostSystems (system: f nixpkgs.legacyPackages.${system});
      # The guest comes in two flavors with the same userland and /etc:
      #   mkGuest       sixos: an s6/s6-rc service graph, with `six-guest`
      #   mkPlainGuest  no sixos, no s6: a shell and the setup script
      mkGuest = pkgs: pkgs.callPackage ./six-guest.nix { inherit sixos infuse; };
      mkPlainGuest = pkgs: pkgs.callPackage ./plain-guest.nix { };
      # Two kinds of platform:
      #   cachePlatforms   — /nix/store + cache.nixos.org (no world rebuild)
      #   rebuildPlatforms — nix-prefix custom storeDir (Bionic Termux / iOS / nix3a.prefix)
      # Own-app APK ids: nix3a.gvx (gvx), n.n3a (rootless), nix3a.prefix (rebuild).
      # "android" / "android-rootless" / "android-prefix" / "prefix" are shorthands.
      cachePlatforms = [
        "android-gvx"
        "android-rootless-termux"
        "android-rootless-app"
        "switch2"
        "ios"
        "windows"
      ];
      rebuildPlatforms = [
        "android-prefix-termux"
        "android-prefix-app"
        "ios-prefix"
      ];
      allPlatforms = cachePlatforms ++ rebuildPlatforms;
      platforms = allPlatforms;
      expandPlatforms =
        ps:
        lib.unique (
          lib.concatMap (
            p:
            if p == "android" then
              [
                "android-gvx"
                "android-rootless-termux"
                "android-rootless-app"
              ]
            else if p == "android-rootless" then
              [
                "android-rootless-termux"
                "android-rootless-app"
              ]
            else if p == "android-prefix" then
              [
                "android-prefix-termux"
                "android-prefix-app"
              ]
            else if p == "prefix" then
              [
                "android-prefix-termux"
                "android-prefix-app"
                "ios-prefix"
              ]
            else
              [ p ]
          ) ps
        );
      # Shared option bags copy onto specific backends when those keys are absent.
      expandPlatformOptions =
        opts:
        let
          androidShared = opts.android or { };
          rootlessShared = opts.android-rootless or androidShared;
          prefixShared = opts.prefix or { };
          androidPrefixShared = opts.android-prefix or prefixShared;
        in
        removeAttrs opts [
          "android"
          "android-rootless"
          "android-prefix"
          "prefix"
        ]
        // {
          android-gvx = opts.android-gvx or androidShared;
          android-rootless-termux = opts.android-rootless-termux or rootlessShared;
          android-rootless-app = opts.android-rootless-app or rootlessShared;
          android-prefix-termux = opts.android-prefix-termux or androidPrefixShared;
          android-prefix-app = opts.android-prefix-app or androidPrefixShared;
          ios-prefix = opts.ios-prefix or prefixShared;
        };
      bridgePackages =
        pkgs:
        (import ./guest-bridge.nix {
          inherit pkgs;
          termuxApiPackage = termux-api-package;
        }).packages;

      # Everything built from a guest, for the host `pkgs`. `guestFor` is
      #   pkgs: { platform, extraPackages ? [ ], options ? { }, user ? { } }: guest
      # `platforms` picks which launchers to build (default: all). Same CPU can
      # still differ per platform; `platformOptions.<name>` is passed through as
      # `options` (Android-only flakes, per-platform knobs, …).
      #   shared    tools, SDKs, patched upstream trees
      #   perGuest  disk images, folder, archives and launcher bundles
      mkTargets =
        {
          pkgs,
          guestFor,
          platforms ? allPlatforms,
          platformOptions ? { },
        }:
        let
          guestPkgs = nixpkgs.legacyPackages;
          aarch64 = guestPkgs.aarch64-linux;
          x86_64 = guestPkgs.x86_64-linux;
          platforms' = expandPlatforms platforms;
          platformOptions' = expandPlatformOptions platformOptions;
          want = p: builtins.elem p platforms';
          call =
            cpu: platform: extra:
            guestFor cpu {
              inherit platform;
              extraPackages = extra;
              options = platformOptions'.${platform} or { };
            };
          # Only instantiate guests for enabled platforms (no shared "default").
          guests =
            { }
            // lib.optionalAttrs (want "switch2") {
              switch2 = call aarch64 "switch2" [ ];
            }
            // lib.optionalAttrs (want "android-gvx") {
              android-gvx = call aarch64 "android-gvx" (bridgePackages aarch64);
            }
            // lib.optionalAttrs (want "android-rootless-termux") {
              android-rootless-termux = call aarch64 "android-rootless-termux" [ ];
            }
            // lib.optionalAttrs (want "android-rootless-app") {
              android-rootless-app = call aarch64 "android-rootless-app" [ ];
            }
            // lib.optionalAttrs (want "android-prefix-termux") {
              # Template guest only; packages from nix-prefix (Termux storeDir).
              android-prefix-termux = call aarch64 "android-prefix-termux" [ ];
            }
            // lib.optionalAttrs (want "android-prefix-app") {
              # Own-app prefix (/data/data/nix3a.prefix/files/nix); APK id nix3a.prefix.
              android-prefix-app = call aarch64 "android-prefix-app" [ ];
            }
            // lib.optionalAttrs (want "ios") {
              ios = call aarch64 "ios" [ ];
            }
            // lib.optionalAttrs (want "ios-prefix") {
              ios-prefix = call aarch64 "ios-prefix" [ ];
            }
            // lib.optionalAttrs (want "windows") {
              windows-amd64 = call x86_64 "windows" [ ];
              windows-arm64 = call aarch64 "windows" [ ];
            };
          # Shared rootfs-* attrs come from one enabled cache guest (prefer
          # switch2 for compressed Btrfs layouts). Each launcher still uses its
          # own guest via guests.<platform>.
          hasCacheGuest =
            guests ? switch2
            || guests ? ios
            || guests ? "android-gvx"
            || guests ? "android-rootless-termux"
            || guests ? "android-rootless-app";
          layoutGuest =
            if hasCacheGuest then
              guests.switch2 or guests.ios or guests."android-gvx" or guests."android-rootless-termux"
                or guests."android-rootless-app"
            else
              null;
          guestPackages =
            if layoutGuest != null then
              import ./guest-packages.nix {
                inherit pkgs;
                guest = layoutGuest;
              }
            else
              { };
          launcher = import ./launcher-packages.nix {
            inherit pkgs inputs guests;
            enablePlatforms = platforms';
          };
          # Host-CPU folder try / init smoke tests (not a lib.allPlatforms entry).
          hostDir = import ./guest-folder.nix {
            inherit pkgs;
            inherit
              (import ./guest-image.nix {
                inherit pkgs;
                guest = guestFor pkgs {
                  platform = "switch2";
                  extraPackages = [ ];
                  options = { };
                };
              })
              tree
              ;
          };
        in
        {
          inherit (launcher) shared;
          perGuest =
            guestPackages
            // launcher.perGuest
            // {
              run-guest-dir = import ./guest-run.nix {
                inherit pkgs;
                dir = hostDir;
              };
              test-init = import ./guest-init-test.nix {
                inherit pkgs;
                dir = hostDir;
              };
            };
        };

      flavors = {
        sixos = mkGuest;
        plain = mkPlainGuest;
      };
      packagesFor =
        pkgs:
        let
          targets = lib.mapAttrs (_: guestFor: mkTargets { inherit pkgs guestFor; }) flavors;
        in
        targets.sixos.shared
        // targets.sixos.perGuest
        // lib.mapAttrs' (n: v: lib.nameValuePair "${n}-plain" v) (
          removeAttrs targets.plain.perGuest [ "default" ]
        );

      serviceTests = forHosts (pkgs: import ./service-check.nix { inherit pkgs mkGuest; });
    in
    {
      # Home Manager modules re-exported from nix-prefix (Termux apt + prefix env).
      homeManagerModules = {
        termux = nix-prefix.homeManagerModules.termux;
        termuxPackages = nix-prefix.homeManagerModules.termuxPackages;
        termuxServices = nix-prefix.homeManagerModules.termuxServices;
      };

      lib = {
        inherit
          mkGuest
          mkPlainGuest
          mkTargets
          bridgePackages
          platforms
          allPlatforms
          cachePlatforms
          rebuildPlatforms
          expandPlatforms
          expandPlatformOptions
          ;
        # Prefixed-store helpers (Bionic Termux, rootless iOS). Rebuilding the
        # world: use these instead of cache.nixos.org /nix/store guests.
        nixPrefix = nix-prefix.lib;
        mkImage = args: import ./guest-image.nix args;
        # mkOneshot / mkLongrun / compile for writing sixos services.
        mkServices =
          pkgs:
          import ./six-services.nix {
            inherit pkgs sixos infuse;
          };
        # `packages` for your flake: every layout and launcher, built from
        # your guest. See templates/guest.
        mkPackages =
          {
            system,
            guestFor,
            platforms ? allPlatforms,
            platformOptions ? { },
          }:
          let
            targets = mkTargets {
              pkgs = nixpkgs.legacyPackages.${system};
              inherit guestFor platforms platformOptions;
            };
          in
          targets.shared // targets.perGuest;
        # Only what is built from the guest (no tools, SDKs, patched sources),
        # for a second guest next to the first.
        mkGuestPackages =
          {
            system,
            guestFor,
            platforms ? allPlatforms,
            platformOptions ? { },
          }:
          removeAttrs
            (mkTargets {
              pkgs = nixpkgs.legacyPackages.${system};
              inherit guestFor platforms platformOptions;
            }).perGuest
            [ "default" ];
      };

      templates.default = {
        path = ./templates/guest;
        description = "Your own guest configuration (sixos or plain) on top of nix3a";
      };

      packages = forHosts packagesFor;
      checks = lib.mapAttrs (
        system: tests:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          plainTree =
            (import ./guest-image.nix {
              inherit pkgs;
              guest = mkPlainGuest pkgs { };
            }).tree;
        in
        let
          packages = packagesFor pkgs;
          # Every patched upstream tree still applies (applyPatches).
          sources = {
            inherit (packages)
              nx2linux-source
              termux-source
              termux-merged-source
              termux-prefix-source
              termux-rootless-source
              gvx-source
              linuxrunner-source
              kernarium-source
              ;
          };
          platforms = import ./platform-check.nix {
            inherit
              pkgs
              mkGuest
              bridgePackages
              allPlatforms
              cachePlatforms
              rebuildPlatforms
              expandPlatforms
              ;
            termuxGvxSource = packages.termux-source;
            termuxRootlessSource = packages.termux-rootless-source;
            termuxPrefixSource = packages.termux-prefix-source;
            homeAndroidNix = ./templates/guest/home-android.nix;
            homePrefixNix = ./templates/guest/home-prefix.nix;
            termuxHmModule = ./nix-prefix/home-manager/termux.nix;
            termuxPackagesNix = ./nix-prefix/home-manager/termux-packages.nix;
            termuxBootstrapPackagesNix = ./nix-prefix/home-manager/termux-bootstrap-packages.nix;
            termuxServicesNix = ./nix-prefix/home-manager/termux-services.nix;
          };
          # Baked NIX_ROOTLESS_HOME + run wrappers against a fake upstream.
          rootless-installers =
            let
              fakeBundle = pkgs.runCommand "fake-rootless-bundle" { } ''
                mkdir -p $out/store
                cat > $out/install <<'INSTALL'
                #!/bin/sh
                set -eu
                root=$NIX_ROOTLESS_HOME
                mkdir -p "$root/bin" "$root/var/nix/db" "$root/var/nix/gcroots" \
                  "$root/long_store/fake-cacert/etc/ssl/certs" "$root/s"
                printf '%s\n' "home=''${NIX_ROOTLESS_HOME:-unset}" > "$root/bin/probe"
                printf '%s\n' "preload=''${LD_PRELOAD:-unset}" > "$root/bin/preload"
                printf '%s\n' 'echo activated' > "$root/activate"
                printf '#!%s\nexit 0\n' /bin/sh > "$root/bin/nix-store"
                chmod +x "$root/bin/nix-store"
                : > "$root/var/nix/db/db.sqlite"
                printf '%s\n' "$root/s" > "$root/var/nix/rootless-links"
                printf 'fake cert\n' > "$root/long_store/fake-cacert/etc/ssl/certs/ca-bundle.crt"
                ln -sfn "$root/long_store/fake-cacert" "$root/var/nix/gcroots/cacert"
                echo "fake-upstream args:$*"
                INSTALL
                chmod +x $out/install
                printf '#!/bin/sh\nexit 0\n' > $out/bootstrap
                chmod +x $out/bootstrap
                : > $out/registration
                : > $out/store-paths
              '';
              wrap = import ./nix-rootless-android.nix {
                inherit pkgs;
                upstreamBundle = fakeBundle;
              };
              # Sandbox-safe paths (short enough for the path-patch budget).
              testTermux = wrap.mkInstaller {
                pname = "nix-rootless-termux-test-install.sh";
                home = "/tmp/nix3a-rl-termux/n";
                label = "test Termux";
                requireDir = "/tmp/nix3a-rl-termux";
                postInstall = ''
                  echo "post-install-ok"
                '';
              };
              testApp = wrap.mkInstaller {
                pname = "nix-rootless-app-test-install.sh";
                home = "/tmp/nix3a-rl-app/n";
                label = "test app";
                requireDir = "/tmp/nix3a-rl-app";
              };
            in
            pkgs.runCommand "rootless-installers-check"
              {
                nativeBuildInputs = [
                  pkgs.coreutils
                  pkgs.gnugrep
                  pkgs.bash
                  pkgs.python3
                  pkgs.stdenv.cc
                  pkgs.patchelf
                  pkgs.gnutar
                  pkgs.gzip
                ];
              }
              ''
                set -eu
                grep -F "NIX_ROOTLESS_HOME='/data/data/com.termux/files/n'" ${wrap.termux}
                grep -F "NIX_ROOTLESS_HOME='/data/data/n.n3a/files/n'" ${wrap.app}
                grep -F 'stock Termux (com.termux)' ${wrap.termux}
                grep -F 'nix-rootless app (n.n3a)' ${wrap.app}
                grep -F 'homeManagerModules.termuxPackages' ${wrap.termux}
                grep -F 'Usage: sh $0 [--upgrade|--repair]' ${wrap.termux}
                grep -F 'termux.services.enable' ${wrap.termux}

                echo "== regression: Termux Bionic LD_PRELOAD =="
                # Simulate Termux's preload shim: a Bionic-style library whose
                # DT_NEEDED is libc.so. glibc's loader then resolves libc.so
                # against a glibc lib dir and hits the non-ELF linker script,
                # exactly like the reported "invalid ELF header" failure.
                mkdir -p termux-preload/lib
                printf 'int nix3a_preload_dummy(void) { return 0; }\n' > termux-preload/preload.c
                $CC -shared -fPIC termux-preload/preload.c -o termux-preload/libtermux-exec-ld-preload.so
                patchelf --add-needed libc.so termux-preload/libtermux-exec-ld-preload.so
                {
                  echo '/* GNU ld script'
                  echo '   Use the shared library, but some functions are only in'
                  echo '   the static library, so try that secondarily.  */'
                  echo 'OUTPUT_FORMAT(elf64-littleaarch64)'
                  echo 'GROUP ( /nix/store/00000000000000000000000000000000-glibc-2.40-218/lib/libc.so.6 /nix/store/00000000000000000000000000000000-glibc-2.40-218/lib/libc_nonshared.a AS_NEEDED ( /nix/store/00000000000000000000000000000000-glibc-2.40-218/lib/ld-linux-aarch64.so.1 ) )'
                } > termux-preload/lib/libc.so
                FAKE_PRELOAD="$PWD/termux-preload/libtermux-exec-ld-preload.so"
                FAKE_PRELOAD_LIBS="$PWD/termux-preload/lib"
                PROBE="${pkgs.coreutils}/bin/true"
                if LD_PRELOAD="$FAKE_PRELOAD" LD_LIBRARY_PATH="$FAKE_PRELOAD_LIBS" "$PROBE" 2>preload-error; then
                  echo "expected simulated Termux preload to fail" >&2
                  exit 1
                fi
                grep -F 'invalid ELF header' preload-error

                echo "== functional: termux wrapper =="
                mkdir -p /tmp/nix3a-rl-termux
                export HOME=$(mktemp -d)
                LD_PRELOAD="$FAKE_PRELOAD" LD_LIBRARY_PATH="$FAKE_PRELOAD_LIBS" ${testTermux} 2>/dev/null | tee termux-out
                grep -F 'home=/tmp/nix3a-rl-termux/n' /tmp/nix3a-rl-termux/n/bin/probe
                grep -F 'preload=' /tmp/nix3a-rl-termux/n/bin/preload
                grep -F 'shimbin' /tmp/nix3a-rl-termux/n/activate
                grep -F 'post-install-ok' termux-out
                grep -F 'experimental-features = nix-command flakes' /tmp/nix3a-rl-termux/n/etc/nix.conf
                grep -Fq '/tmp/nix3a-rl-termux/n/activate' "$HOME/.bashrc"
                # Termux LD_PRELOAD stays set; Nix commands are wrapped instead.
                test -x /tmp/nix3a-rl-termux/n/shim-exec
                test -x /tmp/nix3a-rl-termux/n/sync-shims
                ${testTermux} --upgrade | tee termux-up
                grep -F 'fake-upstream args:--upgrade' termux-up
                if ${testTermux} --nope; then echo "expected usage failure" >&2; exit 1; fi
                # The shebang works, and shims of removed commands go away.
                test "$(head -c 9 ${testTermux})" = '#!/bin/sh'
                ln -s ../shim-exec /tmp/nix3a-rl-termux/n/shimbin/removed-command
                NIX_ROOTLESS_HOME=/tmp/nix3a-rl-termux/n /tmp/nix3a-rl-termux/n/sync-shims
                test ! -L /tmp/nix3a-rl-termux/n/shimbin/removed-command
                test -L /tmp/nix3a-rl-termux/n/shimbin/nix-store
                # Repair restores our files without running the upstream installer.
                rm -f /tmp/nix3a-rl-termux/n/sigsys.so /tmp/nix3a-rl-termux/n/etc/nix.conf /tmp/nix3a-rl-termux/n/shim-exec /tmp/nix3a-rl-termux/n/sync-shims
                sed -i '/^# nix3a shimbin/,$d' /tmp/nix3a-rl-termux/n/activate
                ${testTermux} --repair | tee termux-repair
                if grep -F 'fake-upstream args' termux-repair; then echo "repair ran upstream installer" >&2; exit 1; fi
                grep -F 'Repairing nix-rootless for test Termux' termux-repair
                grep -F 'experimental-features = nix-command flakes' /tmp/nix3a-rl-termux/n/etc/nix.conf
                grep -F 'shimbin' /tmp/nix3a-rl-termux/n/activate
                test -x /tmp/nix3a-rl-termux/n/shim-exec
                test -x /tmp/nix3a-rl-termux/n/sync-shims
                test -s /tmp/nix3a-rl-termux/n/sigsys.so
                # Repair restores a missing activate without the upstream installer.
                rm -f /tmp/nix3a-rl-termux/n/activate
                ${testTermux} --repair | tee termux-repair-activate
                if grep -F 'fake-upstream args' termux-repair-activate; then echo "repair ran upstream installer" >&2; exit 1; fi
                grep -F 'Restoring /tmp/nix3a-rl-termux/n/activate' termux-repair-activate
                grep -F "export NIX_ROOTLESS_HOME='/tmp/nix3a-rl-termux/n'" /tmp/nix3a-rl-termux/n/activate
                grep -F "export NIX_SSL_CERT_FILE='/tmp/nix3a-rl-termux/n/long_store/fake-cacert/etc/ssl/certs/ca-bundle.crt'" /tmp/nix3a-rl-termux/n/activate
                grep -F 'shimbin' /tmp/nix3a-rl-termux/n/activate
                grep -F 'experimental-features = nix-command flakes' /tmp/nix3a-rl-termux/n/etc/nix.conf

                echo "== functional: app wrapper =="
                mkdir -p /tmp/nix3a-rl-app
                export HOME=$(mktemp -d)
                # Leftovers from an interrupted install: repair fails, install
                # removes them and installs again.
                mkdir -p /tmp/nix3a-rl-app/n/long_store/stale
                chmod 555 /tmp/nix3a-rl-app/n/long_store/stale
                if ${testApp} --repair; then echo "expected repair failure" >&2; exit 1; fi
                test -d /tmp/nix3a-rl-app/n/long_store/stale
                LD_PRELOAD="$FAKE_PRELOAD" LD_LIBRARY_PATH="$FAKE_PRELOAD_LIBS" ${testApp} 2>/dev/null | tee app-out
                grep -F 'Removing incomplete installation at /tmp/nix3a-rl-app/n' app-out
                test ! -e /tmp/nix3a-rl-app/n/long_store/stale
                grep -F 'home=/tmp/nix3a-rl-app/n' /tmp/nix3a-rl-app/n/bin/probe
                grep -F 'preload=' /tmp/nix3a-rl-app/n/bin/preload
                grep -F 'shimbin' /tmp/nix3a-rl-app/n/activate
                grep -F 'experimental-features = nix-command flakes' /tmp/nix3a-rl-app/n/etc/nix.conf
                test -x /tmp/nix3a-rl-app/n/shim-exec
                test -x /tmp/nix3a-rl-app/n/sync-shims
                grep -Fq '/tmp/nix3a-rl-app/n/activate' "$HOME/.bashrc"

                echo "== release installers: payload offset =="
                # The header embeds a tail offset pointing at the tarball payload.
                for label in termux app; do
                  case $label in termux) path=${wrap.termux};; app) path=${wrap.app};; esac
                  python3 - "$path" <<'PY'
                import re, sys
                data = open(sys.argv[1], "rb").read()
                m = re.search(rb"tail -n \+(\d+)", data)
                assert m, "no tail marker"
                n = int(m.group(1))
                # payload must be a valid gzip tarball
                import gzip, io
                header_lines = data[:m.start()].count(b"\n") + 1
                # find payload start
                lines = data.split(b"\n")
                payload = b"\n".join(lines[n - 1:])
                # strip a trailing newline added by split if present
                gz = gzip.GzipFile(fileobj=io.BytesIO(payload))
                gz.read(1)
                print(f"  payload_line={n} ok")
                PY
                # Verify it actually extracts.
                rm -rf "payload-$label" && mkdir "payload-$label"
                tail -n +"$(python3 -c "import re,sys;print(re.search(rb'tail -n \\+(\\d+)',open('$path','rb').read()).group(1).decode())")" "$path" | tar -xz -C "payload-$label"
                test -f "payload-$label/install"
                test -f "payload-$label/sigsys.so"
                done

                touch "$out"
              '';
        in
        {
          services = tests.check;
          guest-bridge =
            (import ./guest-bridge.nix {
              inherit pkgs;
              termuxApiPackage = termux-api-package;
            }).test;
          # The plain guest has the same userland and none of sixos.
          plain-guest = pkgs.runCommand "plain-guest-check" { } ''
            test -x ${plainTree}/usr/bin/bash
            test -x ${plainTree}/usr/bin/init
            test ! -e ${plainTree}/usr/bin/s6-rc
            test ! -e ${plainTree}/usr/bin/six-guest
            grep -q 'nx2linux-first-login' ${plainTree}/etc/profile
            bash -n ${plainTree}/etc/profile
            bash -n ${plainTree}/usr/bin/init
            touch $out
          '';
          # All lib.allPlatforms guests, path budgets, APK ids, expand shorthands.
          inherit platforms;
          # Back-compat name for the older Android-only bridge check.
          android-platforms = platforms;
          inherit rootless-installers;
          # Stub Termux pkg/apt: managed vs bootstrap vs foreign cleanup.
          termux-packages-unit = import ./nix-prefix/tests/termux-packages-unit.nix {
            inherit pkgs;
            home-managerSrc = home-manager.outPath;
          };
          # Stub Termux runit (sv-enable / sv-disable).
          termux-services-unit = import ./nix-prefix/tests/termux-services-unit.nix {
            inherit pkgs;
            home-managerSrc = home-manager.outPath;
          };
        }
        // sources
        // lib.optionalAttrs (system == "x86_64-linux") {
          # The hosted ARM runner lacks KVM. Run the VM test on hosted x86_64.
          termux-packages-vm = import ./nix-prefix/tests/termux-packages-vm.nix {
            inherit pkgs;
            home-managerSrc = home-manager.outPath;
          };
        }
      ) serviceTests;
      apps = lib.mapAttrs (_: tests: {
        test-services = {
          type = "app";
          program = "${tests.smoke}/bin/six-guest-smoke-test";
          meta.description = "Smoke-test the sixos guest supervisor on the local Linux host";
        };
      }) serviceTests;

      formatter = forHosts (pkgs: pkgs.nixfmt);
    };
}
