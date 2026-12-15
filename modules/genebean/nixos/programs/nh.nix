# NixOS companion for genebean.programs.nh (declared in
# modules/genebean/home/programs/nh.nix, where the options and the reasoning
# live). Reads the resolved home-manager value and does the system-level part
# of scheduled cleanup:
#
#   - a root systemd timer running `nh clean all`. On NixOS, home-manager is
#     embedded in the system config, so there are no separate user profile
#     generations to prune - the system profile is everything.
#   - auto-optimise-store, which dedups each path as it is added instead of
#     rescanning the whole store on a timer (incremental, so almost no extra
#     I/O - the cheapest option on an SD card). It only affects paths added
#     from now on; an already-populated store needs a one-off
#     `sudo nix-store --optimise` to catch up.
#   - min-free / max-free: a safety net, not the primary cleanup. If free
#     space drops below min-free during a build, Nix garbage-collects
#     unreferenced paths until max-free is available. Matters on small-disk
#     hosts such as pigate. Values are bytes.
#
# Do not also enable nix.gc.automatic on a host that uses this: the NixOS
# programs.nh module only warns about the pair, it does not stop it, and the
# two would then fight over the same store.
{
  config,
  lib,
  username,
  ...
}:
let
  cfg = config.home-manager.users.${username}.genebean.programs.nh;
in
{
  config = lib.mkIf (cfg.enable && cfg.clean.enable) {
    nix.settings = {
      auto-optimise-store = true;
      max-free = 5 * 1024 * 1024 * 1024; # 5 GiB
      min-free = 2 * 1024 * 1024 * 1024; # 2 GiB
    };

    programs.nh = {
      enable = true;
      clean = {
        enable = true;
        inherit (cfg.clean) dates extraArgs;
      };
    };
  };
}
