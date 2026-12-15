# genebean.programs.nh - the `nh` CLI plus scheduled Nix store cleanup.
#
# One option set, delivered per platform:
#
#   - `nh` itself and NH_FLAKE are set here, on every platform, through
#     home-manager's own programs.nh.
#   - Scheduled cleanup (`clean.enable`) is split by who owns the profiles:
#       * NixOS hosts: home-manager is embedded in the system config, so the
#         user has no separate profile generations - everything lives under
#         /nix/var/nix/profiles/system. The NixOS companion
#         (modules/genebean/nixos/programs/nh.nix) runs `nh clean all` as
#         root from a system timer, plus the store settings that go with it.
#       * Everything else (standalone home-manager on Ubuntu, nix-darwin):
#         the user has their own profile generations that no system timer
#         reaches, so this module turns on home-manager's `nh clean user`
#         timer (systemd user timer on Linux, launchd agent on macOS).
#     Exactly one of the two runs on any given host, selected by
#     genebeanLib.isNixOS.
{
  config,
  genebeanLib,
  lib,
  ...
}:
let
  cfg = config.genebean.programs.nh;
in
{
  options.genebean.programs.nh = {
    enable = lib.mkEnableOption "the nh CLI (Nix helper), configured for this repo";

    clean = {
      enable = lib.mkEnableOption ''
        scheduled Nix store cleanup with `nh clean`. On NixOS this is a root
        system timer (`nh clean all`) plus auto-optimise-store and
        min-free/max-free; on other platforms it is a user timer
        (`nh clean user`)'';

      dates = lib.mkOption {
        type = lib.types.singleLineStr;
        default = "weekly";
        description = ''
          How often cleanup runs. systemd.time(7) format on Linux; on macOS it
          must be one of hourly, daily, weekly, monthly, semiannually or
          annually. Weekly is plenty: flash wear comes from writing new store
          paths, not from deleting old ones, so running more often saves
          nothing.
        '';
      };

      # Built here once so the home-manager timer and the NixOS companion
      # always pass identical arguments to `nh clean`.
      extraArgs = lib.mkOption {
        type = lib.types.str;
        default = "--keep ${toString cfg.clean.keep} --keep-since ${cfg.clean.keepSince}";
        description = "Arguments passed to nh clean, derived from keep and keepSince.";
        internal = true;
        readOnly = true;
      };

      keep = lib.mkOption {
        type = lib.types.ints.positive;
        default = 3;
        description = ''
          Always keep at least this many generations per profile, however old
          they are. This is the rollback floor on headless hosts, and the
          reason this uses nh rather than nix.gc.automatic (whose
          --delete-older-than has no such floor).
        '';
      };

      keepSince = lib.mkOption {
        type = lib.types.str;
        default = "7d";
        description = "Also keep every generation and gcroot newer than this (nh duration, e.g. 7d).";
      };
    };

    flake = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "${config.home.homeDirectory}/repos/dots";
      defaultText = lib.literalExpression ''"''${config.home.homeDirectory}/repos/dots"'';
      description = ''
        Path exported as NH_FLAKE, used by `nh os/home/darwin switch|build`
        as the default flake. Defaults to the usual checkout location. Set it
        to null on a host with no checkout (for example pigate, which is
        deployed with deploy-rs from a workstation): no NH_FLAKE is exported
        at all, rather than one pointing at a directory that does not exist.
        `nh clean` never reads it, so cleanup works either way.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    programs.nh = {
      enable = true;
      clean = lib.mkIf (cfg.clean.enable && !genebeanLib.isNixOS) {
        enable = true;
        inherit (cfg.clean) dates extraArgs;
      };
      inherit (cfg) flake;
    };
  };
}
