{ inputs, ... }:
let
  addresses = import ../modules/genebean/data/addresses.nix;
  inherit (import ./default.nix { inherit inputs; }) genebeanLib;
  buzzChannels = import ../modules/genebean/data/buzz-channels.nix;
in
{
  mkDarwinHost =
    {
      system ? "aarch64-darwin",
      hostname,
      username ? "gene",
      additionalModules ? [ ],
      additionalSpecialArgs ? { },
    }:
    inputs.nix-darwin.lib.darwinSystem {
      inherit system;
      specialArgs = {
        inherit
          addresses
          inputs
          hostname
          username
          ;
      }
      // additionalSpecialArgs;
      modules = [
        ./nixpkgs-settings.nix

        inputs.nix-homebrew.darwinModules.nix-homebrew
        {
          nix-homebrew = {
            enable = true; # Install Homebrew under the default prefix
            user = "${username}"; # User owning the Homebrew prefix
            autoMigrate = true; # Automatically migrate existing Homebrew installations
          };
        }

        inputs.home-manager.darwinModules.home-manager
        {
          home-manager = {
            extraSpecialArgs = {
              inherit
                addresses
                inputs
                username
                buzzChannels
                ;
              genebeanLib = genebeanLib // {
                isDarwin = true;
              };
            };
            useGlobalPkgs = true;
            useUserPackages = true;
            users.${username}.imports = [
              ../modules/shared/home/general
              ../modules/shared/home/general/all-gui.nix
              ../modules/hosts/darwin/home.nix
              ../modules/hosts/darwin/${hostname}/home-${username}.nix

              inputs.genebean-neovim.homeManagerModules.default
              inputs.nixpkgs-multiverse.homeManagerModules.default
              { multiverse.enable = true; } # package-version pinning - see flake.nix's nixpkgs-multiverse input
              inputs.private-flake.homeManagerModules.private.git
              (inputs.private-flake.homeManagerModules.private.${hostname} or { })
              inputs.self.homeManagerModules.genebean
              inputs.sops-nix.homeManagerModule # user-level secrets management
            ];
          };
        }

        inputs.nixpkgs-multiverse.darwinModules.default
        { multiverse.enable = true; } # package-version pinning - see flake.nix's nixpkgs-multiverse input
        inputs.self.darwinModules.genebean
        ../modules/hosts/darwin # system-wide stuff
        ../modules/hosts/darwin/${hostname} # host specific stuff
      ]
      ++ additionalModules; # end modules
    }; # end darwinSystem
}
