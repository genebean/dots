{
  description = "A flake for all my stuff";
  # Binary caches for flake inputs that don't propagate their own nixConfig
  # when consumed as inputs rather than run directly.
  nixConfig = {
    extra-substituters = [
      "https://attic.home.technicalissues.us/genebean" # genebean/dots#677 - self-hosted, private; also needs netrc-file auth, see modules/shared/home/general/default.nix
      "https://cache.numtide.com" # numtide/system-manager
      "https://cache.thalheim.io" # mic92/sops-nix
      "https://nix-community.cachix.org" # home-manager, disko, impermanence, nixos-anywhere, plasma-manager
      "https://nixos-raspberrypi.cachix.org" # nixos-raspberrypi: pre-built vendor kernel/firmware for kiosk-gene-desk
    ];
    extra-trusted-public-keys = [
      "cache.thalheim.io-1:R7msbosLEZKrxk/lKxf9BTjOOH7Ax3H0Qj0/6wiHOgc="
      "genebean:D/vLF3Og99oG4yeY4f7oEJjhfVvq3eTgVbSzkfTmonA="
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "nixos-raspberrypi.cachix.org-1:4iMO9LXa8BqhU+Rpg6LQKiGa2lsNh/j2oiYLNOQ5sPI="
    ];
  };
  inputs = {
    # Where we get most of our software. Giant mono repo with recipes
    # called derivations that say how to build software.
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixpkgs-unstable";

    # Pins individual packages to an exact version by resolving against
    # nixpkgs' full history, instead of a dedicated flake input per pin (the
    # now-removed nixpkgs-unstable-php-security pattern this replaced for
    # WordPress). Only useful for a version that has already shipped on some
    # nixpkgs channel. The module is enabled (multiverse.enable = true) in
    # lib/mkNixosHost.nix, lib/mkDarwinHost.nix and lib/mkHomeConfig.nix.
    # Nothing currently pins a package through it (mcp-nixos used to, until
    # the move to 26.11); it stays wired up for the next time a package
    # needs an exact version.
    nixpkgs-multiverse.url = "github:fzakaria/nixpkgs-multiverse";

    compose2nix = {
      url = "github:aksiksi/compose2nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    cup-collector = {
      # Pinned to a commit, not a vX.Y.Z tag like usual: 924eb10 is the
      # merge of genebean/cup-collector#257 (pin OIDC checks to
      # [pkce, state] - fixes pocket-id rejecting every sign-in with
      # invalid_state, see nixnuc/default.nix's extraHosts comment for
      # the related DNS-race issue this surfaced alongside), merged to
      # main but not yet cut into a release tag. Revert to a normal
      # github:genebean/cup-collector/vX.Y.Z tag once one exists that
      # includes this commit.
      url = "github:genebean/cup-collector/924eb109023c255631ed21501cdbb3db3b672758";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Linting and formatting
    deadnix = {
      url = "github:astro/deadnix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Format disks with nix-config
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Codified remote deploys (build/copy/activate + automatic rollback)
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Determinate Nix, for wrapping system-manager (packages.system-manager
    # below) on home-manager-only Linux hosts, which run Determinate Nix.
    # Pinned to a release tag and deliberately NOT following our nixpkgs:
    # untouched, packages.<system>.default evaluates to exactly the store
    # path Determinate built and serves from install.determinate.systems
    # (signed with the cache.flakehub.com keys Determinate's own nix.conf
    # already trusts), so it downloads instead of compiling Nix. Bump the
    # tag alongside the hosts' own Determinate upgrades.
    determinate-nix.url = "github:DeterminateSystems/nix-src/v3.25.0";

    genebean-neovim = {
      url = "github:genebean/neovim-flake";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };

    # My oh-my-posh theme
    genebean-omp-themes = {
      url = "github:genebean/my-oh-my-posh-themes";
      flake = false;
    };

    hermes-agent = {
      url = "github:NousResearch/hermes-agent/v0.22.5";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hermes-social-digest-pipeline = {
      url = "github:genebean/HermesSocialDigestPipeline";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hermes-social-summerizer = {
      url = "github:genebean/HermesSocialSummerizer";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Manages things in home directory
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Wipes / to tmpfs on every boot, bind-mounting an explicit allowlist
    # of paths back in from a persistent partition
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };

    nix-auth = {
      url = "github:numtide/nix-auth";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Controls system level software and settings including fonts on macOS
    nix-darwin = {
      url = "github:lnl7/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Manage flatpaks
    nix-flatpak.url = "github:gmodena/nix-flatpak"; # unstable branch. Use github:gmodena/nix-flatpak/?ref=<tag> to pin releases.

    # Manage Homebrew itself
    nix-homebrew = {
      url = "github:zhaofengli-wip/nix-homebrew";
    };

    nixos-anywhere = {
      url = "github:nix-community/nixos-anywhere";
      inputs = {
        disko.follows = "disko";
        nixpkgs.follows = "nixpkgs";
        nixos-stable.follows = "nixpkgs";
      };
    };

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Source of nixos-anywhere's own default kexec image - used directly
    # (not just transitively) to build a custom kexec tarball with the
    # bcachefs out-of-tree module added, for installing a bcachefs root.
    nixos-images = {
      url = "github:nix-community/nixos-images";
      inputs.nixos-stable.follows = "nixpkgs";
      inputs.nixos-unstable.follows = "nixpkgs-unstable";
    };

    # Raspberry Pi hardware support: vendor kernel/firmware packages and a
    # proper declarative bootloader (boot.loader.raspberry-pi) that keeps
    # /boot/firmware in sync on every switch, instead of the one-shot
    # image population nixpkgs' own sd-image module does. Deliberately
    # not following our nixpkgs - its vendor kernel/firmware overlays are
    # pinned to whatever nixpkgs revision it ships with.
    nixos-raspberrypi.url = "github:nvmd/nixos-raspberrypi";

    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };

    # Private flake for sensitive configs
    private-flake = {
      url = "git+https://git.home.technicalissues.us/genebean/private-flake";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        simple-nixos-mailserver.follows = "simple-nixos-mailserver";
        sops-nix.follows = "sops-nix";
      };
    };

    simple-nixos-mailserver = {
      url = "gitlab:simple-nixos-mailserver/nixos-mailserver/nixos-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Secrets managemnt
    sops-nix = {
      url = "github:mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Linting and formatting
    statix = {
      url = "github:astro/statix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    system-manager = {
      url = "github:numtide/system-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    viscosity-cli = {
      url = "github:genebean/viscosity-cli/nix-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    ytdlfin = {
      url = "github:genebean/ytdlfin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

  }; # end inputs
  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      # Functions that setup systems
      localLib = import ./lib { inherit inputs; };
      forAllSystems = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
    in
    {
      darwinModules.genebean = ./modules/genebean/darwin;
      homeManagerModules.genebean = ./modules/genebean/home;
      nixosModules.genebean = ./modules/genebean/nixos;
      systemManagerModules.genebean = ./modules/genebean/system-manager;

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);

      # Darwin (macOS) hosts
      darwinConfigurations = {
        mightymac = localLib.mkDarwinHost {
          hostname = "mightymac";
          username = "gene.liverman";
        };
        # PR validation exercises the complete macOS configuration without
        # realizing the nested Linux VM closure. The normal mightymac output
        # above remains unchanged and includes its local Linux builder.
        mightymac-ci = localLib.mkDarwinHost {
          hostname = "mightymac";
          username = "gene.liverman";
          additionalModules = [
            ({ lib, ... }: {
              nix.linux-builder.enable = lib.mkForce false;
            })
          ];
        };
      }; # end darwinConfigurations

      # NixOS hosts
      nixosConfigurations = {
        bigboy = localLib.mkNixosHost {
          hostname = "bigboy";
          additionalModules = [
            inputs.nixos-hardware.nixosModules.lenovo-thinkpad-p52
          ];
          # includeDisplayLink's `? true` default in bigboy/default.nix is
          # never actually honored here - confirmed via --show-trace: the
          # module system's specialArgs injection requires a custom arg
          # name (anything outside config/lib/pkgs/options) to be provided
          # explicitly via specialArgs/_module.args, Nix-level function
          # defaults notwithstanding. bigboy-ci already works around this
          # by setting it to false below; the real host needs the same
          # explicit treatment, just true instead.
          additionalSpecialArgs.includeDisplayLink = true;
        };
        # CI validates the complete host closure except DisplayLink, whose
        # upstream source requires manual EULA acceptance and cannot be fetched
        # reproducibly on an ephemeral runner. The real bigboy output above is
        # unchanged.
        bigboy-ci = localLib.mkNixosHost {
          hostname = "bigboy";
          additionalModules = [
            inputs.nixos-hardware.nixosModules.lenovo-thinkpad-p52
          ];
          additionalSpecialArgs.includeDisplayLink = false;
        };
        hetznix01 = localLib.mkNixosHost {
          hostname = "hetznix01";
          additionalModules = [
            inputs.private-flake.nixosModules.private.hetznix01
          ];
        };
        hetznix02 = localLib.mkNixosHost {
          system = "aarch64-linux";
          hostname = "hetznix02";
          additionalModules = [
            # inputs.simple-nixos-mailserver.nixosModules.default
          ];
        };
        kiosk-entryway = localLib.mkNixosHost {
          # Lenovo IdeaCentre Q190
          hostname = "kiosk-entryway";
          additionalModules = [
            inputs.private-flake.nixosModules.private.kiosk
          ];
        };
        kiosk-gene-desk = localLib.mkNixosHost {
          system = "aarch64-linux";
          hostname = "kiosk-gene-desk";
          additionalModules = [
            inputs.impermanence.nixosModules.impermanence
            inputs.nixos-raspberrypi.lib.inject-overlays
            inputs.nixos-raspberrypi.nixosModules.nixpkgs-rpi
            # Replaces inputs.nixos-hardware.nixosModules.raspberry-pi-4 -
            # nixos-raspberrypi provides the same hardware support plus the
            # declarative boot.loader.raspberry-pi module disko needs.
            inputs.nixos-raspberrypi.nixosModules.raspberry-pi-4.base
            inputs.nixos-raspberrypi.nixosModules.raspberry-pi-4.display-vc4
            inputs.nixos-raspberrypi.nixosModules.trusted-nix-caches
            inputs.private-flake.nixosModules.private.kiosk
          ];
          additionalSpecialArgs = {
            inherit (inputs) nixos-raspberrypi;
          };
        };
        nixnuc = localLib.mkNixosHost {
          hostname = "nixnuc";
          additionalModules = [
            inputs.cup-collector.nixosModules.default
            # Not hermes-social-digest-pipeline's module - the collector
            # moved to Danny's own container (hermes-agent-fleet-plan
            # issue 40). hermes-social-summerizer stays: it backs
            # social-reader-mcp, the MCP server itself, unrelated to the
            # collector and not being touched.
            inputs.hermes-social-summerizer.nixosModules.default
            inputs.private-flake.nixosModules.private.nixnuc
            inputs.ytdlfin.nixosModules.default
          ];
        };
        # DMZ reverse-proxy/edge host, split off of nixnuc - headless, no
        # impermanence (that's kiosk-gene-desk's use case, not a gateway's)
        # and no display-vc4/private-flake-kiosk modules.
        pigate = localLib.mkNixosHost {
          system = "aarch64-linux";
          hostname = "pigate";
          additionalModules = [
            inputs.nixos-raspberrypi.lib.inject-overlays
            inputs.nixos-raspberrypi.nixosModules.nixpkgs-rpi
            inputs.nixos-raspberrypi.nixosModules.raspberry-pi-4.base
            inputs.nixos-raspberrypi.nixosModules.trusted-nix-caches
          ];
          additionalSpecialArgs = {
            inherit (inputs) nixos-raspberrypi;
          };
        };
        # This machines is currently running Ubuntu and
        # configured with home-manager only.
        #
        #rainbow-planet = localLib.mkNixosHost {
        #  hostname = "rainbow-planet";
        #  additionalModules = [
        #    inputs.nixos-hardware.nixosModules.dell-xps-13-9360
        #  ];
        #};
        star1 = localLib.mkNixosHost {
          hostname = "star1";
          additionalModules = [
            inputs.nixos-hardware.nixosModules.aoostar-r1-n100
          ];
        };
        tcan-left = localLib.mkNixosHost {
          hostname = "tcan-left";
        };
      }; # end nixosConfigurations

      # Codified remote deploys (`deploy .#<host>`) - see
      # sshUser/profiles.system wiring in lib/mkDeployNode.nix. Every node
      # builds itself (remoteBuild = true) so the deploy can be invoked
      # from any machine that can reach the target over SSH, not just
      # mightymac. `hostname` is used directly as the SSH target, resolved
      # via Tailscale MagicDNS - deliberately not a hardcoded FQDN (e.g.
      # private-flake's own config.private-flake.tailnetDomain), since a
      # baked-in default read at flake-eval time wouldn't reflect a
      # per-host override of that setting anyway.
      deploy.nodes = {
        bigboy = localLib.mkDeployNode {
          hostname = "bigboy";
          system = "x86_64-linux";
          fastConnection = true;
          remoteBuild = true;
        };
        hetznix01 = localLib.mkDeployNode {
          hostname = "hetznix01";
          system = "x86_64-linux";
          fastConnection = false;
          remoteBuild = true;
        };
        hetznix02 = localLib.mkDeployNode {
          hostname = "hetznix02";
          system = "aarch64-linux";
          fastConnection = false;
          remoteBuild = true;
        };
        kiosk-entryway = localLib.mkDeployNode {
          hostname = "kiosk-entryway";
          system = "x86_64-linux";
          fastConnection = true;
          remoteBuild = true;
        };
        kiosk-gene-desk = localLib.mkDeployNode {
          hostname = "kiosk-gene-desk";
          system = "aarch64-linux";
          fastConnection = true;
          remoteBuild = true;
        };
        mightymac = localLib.mkDeployNode {
          hostname = "mightymac";
          system = "aarch64-darwin";
          fastConnection = true;
          remoteBuild = true;
          darwin = true;
          sshUser = "gene.liverman"; # matches mkDarwinHost's username override for this host below
        };
        nixnuc = localLib.mkDeployNode {
          hostname = "nixnuc";
          system = "x86_64-linux";
          fastConnection = true;
          remoteBuild = true;
        };
        pigate =
          (localLib.mkDeployNode {
            hostname = "pigate"; # looked up against nixosConfigurations.pigate below
            system = "aarch64-linux";
            fastConnection = true;
            remoteBuild = true;
          })
          // {
            # mkDeployNode's hostname doc comment assumes Tailscale MagicDNS
            # resolution - pigate deliberately has no Tailscale, so "pigate"
            # itself isn't resolvable. Override just the SSH target to the
            # static DMZ IP; the nixosConfigurations lookup above already
            # happened correctly against the string "pigate".
            hostname = "192.168.23.2";
          };
        star1 = localLib.mkDeployNode {
          hostname = "star1";
          system = "x86_64-linux";
          fastConnection = true;
          remoteBuild = true;
        };
        tcan-left = localLib.mkDeployNode {
          hostname = "tcan-left";
          system = "x86_64-linux";
          fastConnection = true;
          remoteBuild = true;
        };
      }; # end deploy.nodes

      # Home Manager (only) users
      homeConfigurations = {
        gene-x86_64-linux = localLib.mkHomeConfig {
          homeDirectory = "/home/gene";
          username = "gene";
          system = "x86_64-linux";
        };

        gene-aarch64-linux = localLib.mkHomeConfig {
          homeDirectory = "/home/gene";
          username = "gene";
          system = "aarch64-linux";
        };
      }; # end homeConfigurations

      # System-level config for home-manager-only hosts (non-NixOS Linux)
      systemConfigs = {
        gene-x86_64-linux = localLib.mkSystemConfig {
          system = "x86_64-linux";
        };
        gene-aarch64-linux = localLib.mkSystemConfig {
          system = "aarch64-linux";
        };
      }; # end systemConfigs

      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        import ./pkgs { inherit inputs pkgs; }
        // {
          # nixpkgs' build, not the deploy-rs flake's own: that one is in no
          # binary cache and compiles from source (see lib/mkDeployNode.nix).
          # `nix run .#deploy-rs` still works as a fallback on a machine that
          # has not got `deploy` installed.
          inherit (pkgs) deploy-rs;
          # Rendered from the same evaluated option tree every host actually
          # gets (gene-x86_64-linux, not system-dependent - genebean.*'s
          # declared options/descriptions are platform-invariant text, so
          # every system renders identical content using only its own
          # native pkgs for the markdown-rendering step itself). See
          # apps.<system>.update-docs for writing this into docs/ in the
          # repo; `nix build .#genebean-options-doc` alone just leaves it
          # in the Nix store.
          genebean-options-doc =
            let
              inherit (pkgs) lib;
              # This flake's own source root, e.g. /nix/store/<hash>-source/.
              # Option declarations ("Declared by") and any option whose
              # default is a path inside this repo (e.g. secretType.sopsFile's
              # ../../../shared/secrets.yaml) point under it. Rewritten to
              # repo-relative paths before nixosOptionsDoc writes its
              # options.json, for two reasons: the store path changes with
              # ANY edit anywhere in the tree, which would make every entry
              # churn and leave the links unusable from GitHub; and
              # nixosOptionsDoc deliberately strips store references from
              # options.json, so a store path left in its contents makes
              # Determinate Nix (lazy trees) warn "Using 'builtins.derivation'
              # to create a derivation named 'options.json' that references
              # the store path ... without a proper context". Same approach as
              # home-manager's own docs (nix-community/home-manager#8942).
              selfPrefix = "${toString ./.}/";
              stripSelf = lib.replaceStrings [ selfPrefix ] [ "" ];
              # docs/genebean-options.md links "Declared by" entries
              # relative to the docs/ directory it lives in.
              relativeDeclaration =
                decl:
                let
                  declStr = toString decl;
                  rel = lib.removePrefix selfPrefix declStr;
                in
                if lib.hasPrefix selfPrefix declStr then
                  {
                    name = rel;
                    url = "../${rel}";
                  }
                else
                  decl;
            in
            (pkgs.nixosOptionsDoc {
              options = self.homeConfigurations.gene-x86_64-linux.options.genebean;
              transformOptions =
                opt:
                opt
                // {
                  declarations = map relativeDeclaration opt.declarations;
                }
                // lib.optionalAttrs (opt ? default.text) {
                  default = opt.default // {
                    text = stripSelf opt.default.text;
                  };
                }
                // lib.optionalAttrs (opt ? example.text) {
                  example = opt.example // {
                    text = stripSelf opt.example.text;
                  };
                };
              # Several genebean/home modules predate this convention and
              # are missing option descriptions - don't fail the build on
              # that, just let nixos-render-docs warn on stderr.
              warningsAreErrors = false;
            }).optionsCommonMark;
          # system-manager's wrapper puts its own `nix` first on PATH. By
          # default that is nixpkgs' upstream Nix, which reads the host's
          # Determinate-owned /etc/nix/nix.conf and warns "unknown setting
          # 'lazy-trees'" on every nixup/nixdiff. Wrapping it with
          # Determinate Nix instead also means it runs the same Nix as the
          # daemon. The unwrapped package (nix from PATH) is not an option:
          # `switch --sudo` runs the engine under sudo's secure_path, which
          # has no nix on Ubuntu. Linux only - system-manager is Linux-only,
          # and nix-src has no x86_64-darwin package.
          system-manager =
            if nixpkgs.lib.hasSuffix "-linux" system then
              inputs.system-manager.packages.${system}.default.override {
                nix = inputs.determinate-nix.packages.${system}.default;
              }
            else
              inputs.system-manager.packages.${system}.default;
        }
      );

      apps = forAllSystems (system: {
        update-docs = {
          type = "app";
          program = toString (
            nixpkgs.legacyPackages.${system}.writeShellScript "update-docs" ''
              set -euo pipefail
              cd "$(${nixpkgs.legacyPackages.${system}.git}/bin/git rev-parse --show-toplevel)"
              mkdir -p docs
              install -m 0644 "${self.packages.${system}.genebean-options-doc}" docs/genebean-options.md
              echo "Updated docs/genebean-options.md"
            ''
          );
        };
      });

      # Validates every deploy.nodes entry builds (nix flake check) -
      # pure evaluation, zero deploy risk.
      checks = builtins.mapAttrs (
        system: deployLib: deployLib.deployChecks self.deploy
      ) inputs.deploy-rs.lib;
    };
}
