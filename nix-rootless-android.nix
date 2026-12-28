{
  pkgs,
  # Upstream bundle directory from the nix-rootless flake (extracted tree).
  upstreamBundle,
}:
# Thin Android wrappers around nix-rootless's bundle.
# Upstream defaults to $HOME/.nix-rootless, which is too long under Termux
# (…/files/home/.nix-rootless = 46; <prefix>/s/<id> must fit in 43 chars).
# Each wrapper bakes a short NIX_ROOTLESS_HOME and ships as one script.
let
  # Freestanding SIGSYS shim, loaded into glibc processes on Android.
  sigsys =
    pkgs.runCommand "nix-rootless-sigsys"
      {
        nativeBuildInputs = [ pkgs.stdenv.cc ];
      }
      ''
        $CC -shared -fPIC -nostdlib -o $out ${./nix-rootless-sigsys.c}
      '';

  # Patched copy of the upstream bundle: glibc startup syscall sites are
  # patched and the shim is dropped into the bundle root so that the
  # installer can run upstream `install` with LD_PRELOAD=$work/sigsys.so.
  patchedBundle =
    pkgs.runCommand "nix-rootless-patched-bundle"
      {
        nativeBuildInputs = [
          pkgs.python3
        ];
      }
      ''
        cp -r ${upstreamBundle} $out
        chmod -R u+w $out
        python3 ${./nix-rootless-glibc.py} $out
        cp ${sigsys} $out/sigsys.so
        chmod 755 $out/sigsys.so
      '';

  # Tarball embedded in the wrapper (extracted at runtime).
  bundleTarball =
    pkgs.runCommand "nix-rootless-patched-bundle.tar.gz"
      {
        nativeBuildInputs = [ pkgs.gnutar ];
      }
      ''
        tar -czf $out -C ${patchedBundle} .
      '';

  mkInstaller =
    {
      pname,
      home,
      label,
      # Directory that must exist before install (app/Termux files root).
      requireDir,
      # Extra shell lines after a successful upstream install (before exit).
      postInstall ? "",
    }:
    let
      header = pkgs.writeText "${pname}-header" ''
                #!/bin/sh
                set -eu
                # nix3a Android rootless: ${label}
                # Store is path-patched under $NIX_ROOTLESS_HOME/s/…
                export NIX_ROOTLESS_HOME='${home}'
                # Termux preloads a Bionic library (libtermux-exec); glibc's loader
                # would resolve its libc.so against the patched glibc store path.
                unset LD_PRELOAD
                mode=install
                case "$#:$*" in
                  0:) ;;
                  1:--upgrade) mode=upgrade ;;
                  1:--repair) mode=repair ;;
                  *)
                    echo "Usage: sh $0 [--upgrade|--repair]" >&2
                    echo "Installs nix-rootless for ${label} at ${home}" >&2
                    exit 1
                    ;;
                esac
                if [ ! -d '${requireDir}' ]; then
                  echo "Missing ${requireDir}." >&2
                  echo "Run this inside ${label} on the device." >&2
                  exit 1
                fi
                # <prefix>/s/<id> must be ≤ 43 chars (/nix/store/ + 32-char hash).
                links="$NIX_ROOTLESS_HOME/s"
                if [ "''${#links}" -gt 42 ]; then
                  echo "NIX_ROOTLESS_HOME is too long for path patching: $NIX_ROOTLESS_HOME" >&2
                  exit 1
                fi
                if [ "$mode" = repair ]; then
                  if [ ! -f "$NIX_ROOTLESS_HOME/activate" ]; then
                    cert=$(readlink -f "$NIX_ROOTLESS_HOME/var/nix/gcroots/cacert" 2>/dev/null || true)
                    if [ -x "$NIX_ROOTLESS_HOME/bin/nix-store" ] &&
                       [ -f "$NIX_ROOTLESS_HOME/var/nix/db/db.sqlite" ] &&
                       [ -n "$cert" ] && [ -f "$cert/etc/ssl/certs/ca-bundle.crt" ]; then
                      echo "Restoring $NIX_ROOTLESS_HOME/activate"
                      cat > "$NIX_ROOTLESS_HOME/activate" <<EOF
        unset NIX_REMOTE NIX_STORE NIX_STORE_DIR NIX_STATE_DIR NIX_LOG_DIR NIX_ROOTLESS_LINKS
        export NIX_ROOTLESS=1
        export NIX_ROOTLESS_HOME='$NIX_ROOTLESS_HOME'
        export NIX_SSL_CERT_FILE='$cert/etc/ssl/certs/ca-bundle.crt'
        export PATH='$NIX_ROOTLESS_HOME/bin:$NIX_ROOTLESS_HOME/profiles/default/bin':"\$PATH"
        EOF
                    else
                      echo "Nothing to repair: $NIX_ROOTLESS_HOME is not a complete nix-rootless install." >&2
                      echo "Run without --repair to install." >&2
                      exit 1
                    fi
                  fi
                  echo "Repairing nix-rootless for ${label} → $NIX_ROOTLESS_HOME"
                else
                  if [ "$mode" = install ] && [ -e "$NIX_ROOTLESS_HOME" ]; then
                    if [ -L "$NIX_ROOTLESS_HOME/bin" ] &&
                       [ -x "$NIX_ROOTLESS_HOME/bin/nix-store" ] &&
                       [ -f "$NIX_ROOTLESS_HOME/var/nix/db/db.sqlite" ] &&
                       [ -f "$NIX_ROOTLESS_HOME/var/nix/rootless-links" ] &&
                       [ -L "$NIX_ROOTLESS_HOME/var/nix/gcroots/engine" ] &&
                       [ -L "$NIX_ROOTLESS_HOME/var/nix/gcroots/cacert" ]; then
                      echo "Installation directory already exists: $NIX_ROOTLESS_HOME (use --upgrade)" >&2
                      exit 1
                    fi
                    # Leftovers from an interrupted install block install and
                    # upgrade. Remove only an empty or nix-rootless-looking tree.
                    if [ -n "$(ls -A "$NIX_ROOTLESS_HOME" 2>/dev/null)" ] &&
                       [ ! -e "$NIX_ROOTLESS_HOME/long_store" ] &&
                       [ ! -e "$NIX_ROOTLESS_HOME/var/nix" ] &&
                       [ ! -e "$NIX_ROOTLESS_HOME/etc/nix.conf" ] &&
                       [ ! -e "$NIX_ROOTLESS_HOME/s" ] &&
                       [ ! -e "$NIX_ROOTLESS_HOME/activate" ]; then
                      echo "Installation directory is not a nix-rootless install: $NIX_ROOTLESS_HOME" >&2
                      echo "Remove it and run again." >&2
                      exit 1
                    fi
                    echo "Removing incomplete installation at $NIX_ROOTLESS_HOME"
                    chmod -R u+w "$NIX_ROOTLESS_HOME" 2>/dev/null || true
                    rm -rf "$NIX_ROOTLESS_HOME"
                  fi
                  work=$(mktemp -d "''${TMPDIR:-/tmp}/nix3a-rootless.XXXXXXXX")
                  cleanup() { chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"; }
                  trap cleanup EXIT
                  trap 'exit 129' HUP
                  trap 'exit 130' INT
                  trap 'exit 143' TERM
                  # Embedded patched upstream bundle.
                  tail -n +@payload-line@ "$0" | tar -xz -C "$work"
                  echo "Installing nix-rootless for ${label} → $NIX_ROOTLESS_HOME"
                  if [ -f "$work/sigsys.so" ]; then
                    LD_PRELOAD="$work/sigsys.so" "$work/install" "$@"
                  else
                    "$work/install" "$@"
                  fi
                  # Sync the shim into the installation.
                  if [ -f "$work/sigsys.so" ]; then
                    cp -f "$work/sigsys.so" "$NIX_ROOTLESS_HOME/sigsys.so"
                  fi
                fi
                # Upstream no longer enables flakes or nix-command by default.
                conf="$NIX_ROOTLESS_HOME/etc/nix.conf"
                if [ ! -f "$conf" ]; then
                  mkdir -p "$NIX_ROOTLESS_HOME/etc"
                  cat > "$conf" <<'EOF'
        # nix3a: enable flakes and the nix command.
        experimental-features = nix-command flakes
        EOF
                fi
                activate="$NIX_ROOTLESS_HOME/activate"
                echo "Then: . $activate"
                # Keep Termux's LD_PRELOAD for Termux commands; wrap Nix commands instead.
                if [ -f "$activate" ]; then
                  sed -i '/^unset LD_PRELOAD$/d' "$activate" 2>/dev/null || true
                  sed -i '/^# nix3a: Termux preloads Bionic libtermux-exec$/d' "$activate" 2>/dev/null || true
                  cat > "$NIX_ROOTLESS_HOME/shim-exec" <<'EOF'
        #!/bin/sh
        set -eu
        name=$(basename "$0")
        home=$NIX_ROOTLESS_HOME
        real=""
        for d in "$home/bin" "$home/profiles/default/bin"; do
          if [ -f "$d/$name" ] && [ -x "$d/$name" ]; then real="$d/$name"; break; fi
        done
        if [ -z "$real" ]; then
          echo "nix3a: cannot find $name" >&2
          exit 127
        fi
        if [ "$name" = "nix" ]; then
          "$home/sync-shims" >/dev/null 2>&1 || true
          rc=0
          LD_PRELOAD="$home/sigsys.so" "$real" "$@" || rc=$?
          "$home/sync-shims" >/dev/null 2>&1 || true
          exit "$rc"
        fi
        unset LD_PRELOAD
        LD_PRELOAD="$home/sigsys.so" exec "$real" "$@"
        EOF
                  chmod +x "$NIX_ROOTLESS_HOME/shim-exec"
                  cat > "$NIX_ROOTLESS_HOME/sync-shims" <<'EOF'
        #!/bin/sh
        set -eu
        home=$NIX_ROOTLESS_HOME
        mkdir -p "$home/shimbin"
        for l in "$home"/shimbin/*; do
          [ -e "$l" ] || rm -f "$l" 2>/dev/null || true
        done
        for d in "$home/bin" "$home/profiles/default/bin"; do
          [ -d "$d" ] || continue
          for f in "$d"/*; do
            [ -f "$f" ] && [ -x "$f" ] || continue
            b=$(basename "$f")
            target="$home/shimbin/$b"
            [ -e "$target" ] || ln -s "$home/shim-exec" "$target"
          done
        done
        EOF
                  chmod +x "$NIX_ROOTLESS_HOME/sync-shims"
                  "$NIX_ROOTLESS_HOME/sync-shims" >/dev/null 2>&1 || true
                  if ! grep -Fq "nix3a shimbin" "$activate" 2>/dev/null; then
                    printf '\n# nix3a shimbin: keep Termux LD_PRELOAD; wrap Nix commands\n"$NIX_ROOTLESS_HOME/sync-shims" >/dev/null 2>&1 || true\nexport PATH="$NIX_ROOTLESS_HOME/shimbin:$PATH"\n' >> "$activate"
                  fi
                fi
                # Idempotent shell hook so new Termux/app sessions get nix on PATH.
                if [ -n "''${HOME:-}" ] && [ -d "$HOME" ] && [ -w "$HOME" ]; then
                  rc="$HOME/.bashrc"
                  if [ ! -f "$rc" ] || ! grep -Fq "$activate" "$rc" 2>/dev/null; then
                    printf '\n# nix3a nix-rootless (%s)\n. %s\n' "$NIX_ROOTLESS_HOME" "$activate" >> "$rc"
                    echo "Appended activate to $rc"
                  fi
                fi
                ${postInstall}
                exit 0
      '';
    in
    pkgs.runCommand pname { } ''
      payload_line=$(($(wc -l < ${header}) + 1))
      substitute ${header} "$out" --subst-var-by payload-line "$payload_line"
      cat ${bundleTarball} >> "$out"
      chmod +x "$out"
    '';

  termuxPostInstall = ''
    echo "Termux apt + runit (on-device Home Manager, after activate):"
    echo "  imports = ["
    echo "    nix3a.homeManagerModules.termuxPackages"
    echo "    nix3a.homeManagerModules.termuxServices"
    echo "  ];"
    echo "  termux.packages = [ \"git\" \"openssh\" ];"
    echo "  termux.services.enable = true;"
    echo "  termux.services.services.sshd.enable = true;"
  '';
in
{
  inherit mkInstaller;

  termux = mkInstaller {
    pname = "nix-rootless-termux-install.sh";
    home = "/data/data/com.termux/files/n";
    label = "stock Termux (com.termux)";
    requireDir = "/data/data/com.termux/files";
    postInstall = termuxPostInstall;
  };

  app = mkInstaller {
    pname = "nix-rootless-app-install.sh";
    home = "/data/data/n.n3a/files/n";
    label = "nix-rootless app (n.n3a)";
    requireDir = "/data/data/n.n3a/files";
  };
}
