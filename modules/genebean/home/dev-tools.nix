{ lib, ... }:
{
  # A meta-option, not a program: it decides whether the interactive
  # development tooling gets installed at all. That tooling is gigabytes
  # (rustc via cargo alone is ~1.5 GiB), which matters on small-disk
  # appliances like the kiosks - every upgrade needs room for the running
  # system plus the new one. Consumers:
  #   - modules/shared/home/general/default.nix (user packages/programs)
  #   - modules/hosts/nixos/default.nix (system packages, read back via
  #     config.home-manager.users.<user>.genebean.devTools.enable)
  # genebean.kiosk-hardware turns it off by default; any other host can
  # set it to false the same way.
  options.genebean.devTools.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Whether to install the interactive development tooling (language toolchains, linters and language servers, cloud and forge CLIs, AI assistants, neovim). Turn off on appliance-style hosts nobody works on from the shell, where disk is small.";
  };
}
