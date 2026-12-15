{ inputs, ... }:
let
  # deploy-rs's lib.activate.* helpers, but wired to nixpkgs' own deploy-rs
  # package instead of the one deploy-rs's flake builds from source.
  #
  # Why: the flake's own build is a different derivation from nixpkgs' (same
  # version, different recipe) and is in no binary cache, so every machine
  # that needs it compiles ~70 Rust crates - the workstation running
  # `deploy`, and (via the activate-rs wrapper in each node's profile) the
  # target itself, which hurts on an SD-card host like pigate. nixpkgs'
  # deploy-rs is built by Hydra and served by cache.nixos.org. This is the
  # override deploy-rs's own README documents for exactly this purpose.
  #
  # Built once per system (genAttrs is lazy, so unused systems cost nothing)
  # rather than once per node.
  deployLibFor =
    system:
    let
      # Unmodified nixpkgs, source of the cached deploy-rs package.
      pkgs = inputs.nixpkgs.legacyPackages.${system};
      # nixpkgs plus deploy-rs's overlay (for its lib), then the override.
      deployPkgs = import inputs.nixpkgs {
        inherit system;
        overlays = [
          inputs.deploy-rs.overlays.default
          (_final: prev: {
            deploy-rs = {
              inherit (pkgs) deploy-rs;
              inherit (prev.deploy-rs) lib;
            };
          })
        ];
      };
    in
    deployPkgs.deploy-rs.lib;

  deployLibs = inputs.nixpkgs.lib.genAttrs [
    "aarch64-darwin"
    "aarch64-linux"
    "x86_64-linux"
  ] deployLibFor;
in
{
  mkDeployNode =
    {
      hostname, # matches nixosConfigurations.<hostname> (or darwinConfigurations.<hostname> when darwin = true); also used as-is for SSH, resolved via Tailscale MagicDNS
      system,
      fastConnection,
      remoteBuild,
      darwin ? false,
      sshUser ? "gene", # mkDarwinHost defaults to "gene" too, but mightymac overrides username to "gene.liverman" - pass that through explicitly for that node
    }:
    {
      inherit hostname sshUser;
      inherit fastConnection remoteBuild;
      profiles.system = {
        user = "root";
        path =
          if darwin then
            deployLibs.${system}.activate.darwin inputs.self.darwinConfigurations.${hostname}
          else
            deployLibs.${system}.activate.nixos inputs.self.nixosConfigurations.${hostname};
      };
    };
}
