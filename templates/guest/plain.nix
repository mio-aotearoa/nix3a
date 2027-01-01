# The guest without sixos: no s6, no service manager. A login as root runs the
# first-start setup, then home-manager runs as the guest user.
#
# Same `platform` / `extraPackages` / `options` / `user` contract as sixos.nix.
# Branch on platform for packages; home-android / home-switch2 / home-prefix cover HM.
{ nix3a, home-manager }:
pkgs:
{
  platform,
  extraPackages ? [ ],
  options ? { },
  user ? { },
}:
let
  inherit (pkgs) lib;
  user' = user // (options.user or { });
  termuxHostPlatforms = [
    "android-rootless-termux"
    "android-prefix-termux"
  ];
  home =
    import ./mk-home.nix
      {
        inherit home-manager;
        extraModules = lib.optionals (lib.elem platform termuxHostPlatforms) [
          nix3a.homeManagerModules.termuxPackages
          nix3a.homeManagerModules.termuxServices
        ];
      }
      pkgs
      {
        inherit platform;
        user = user';
      };
  activateHome = pkgs.writeShellScript "activate-home-manager" ''
    set -eu
    export HOME=${home.config.home.homeDirectory}
    stamp=$HOME/.local/state/nix3a/home-manager-activated
    if [ -e "$stamp" ]; then exit 0; fi
    export USER=${home.config.home.username}
    export LOGNAME=$USER
    export TMPDIR=/tmp TEMP=/tmp TMP=/tmp
    unset NIX_BUILD_TOP NIX_BUILD_TOP_ORIG
    ${home.activationPackage}/activate
    mkdir -p "$(dirname "$stamp")"
    touch "$stamp"
  '';

  commonPackages = [
    pkgs.htop
    pkgs.ripgrep
    pkgs.home-manager
  ];
  platformPackages = lib.optionals (
    platform == "android-gvx"
    || platform == "android-rootless-termux"
    || platform == "android-rootless-app"
    || platform == "android-prefix-termux"
    || platform == "android-prefix-app"
    || platform == "ios-prefix"
    || platform == "switch2"
  ) [ pkgs.tree ];
in
nix3a.lib.mkPlainGuest pkgs {
  inherit platform;
  user = user';

  extraPackages = extraPackages ++ commonPackages ++ platformPackages;

  # Runs as the guest user at each interactive login; the stamp file makes it
  # activate once (the plain guest has no s6 oneshots).
  extraProfileSetup = ''
    ${activateHome}
  '';
}
