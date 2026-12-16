{ inputs, ... }:
{
  mkSystemConfig =
    {
      system,
      username ? "gene",
    }:
    inputs.system-manager.lib.makeSystemConfig {
      specialArgs = {
        inherit system username;
        # The Determinate Nix version these hosts' daemon is pinned to - the
        # determinate-nix flake input's own package version, so the input's
        # release tag (Renovate-tracked) is the single source of truth. Read
        # by modules/hosts/home-manager-only/system.nix.
        determinateNixVersion = inputs.determinate-nix.packages.${system}.default.version;
      };
      modules = [
        { nixpkgs.hostPlatform = system; }
        inputs.self.systemManagerModules.genebean
        ../modules/hosts/home-manager-only/system.nix
      ];
    };
}
