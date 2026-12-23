# Forgejo server plus its Actions runner, kept together since the runner's
# config directly depends on the server's version and ROOT_URL.
#
# Server package is pkgs.forgejo (regular, non-LTS) from the pinned channel.
# The Actions runner below uses the in-tree services.forgejo-runner module
# and package from the same channel - no nixpkgs-unstable pin is needed on
# nixos-26.11, which ships both.
#
# forgejo-runner is Forgejo's own fork of the Gitea Actions runner - not
# upstream Gitea's act_runner. Confirmed the hard way: the two have genuinely
# different CLIs/registration flows (forgejo-runner takes a --uuid pairing a
# process with a pre-created runner record on the server; act_runner's
# "register --no-interactive" flow has no such concept at all), so
# services.gitea-actions-runner (wraps act_runner) was the wrong module for
# this server regardless of how similar the option shapes looked.
#
# services.forgejo-runner is in-tree on nixos-26.11 (forgejo-runner 13.3.0).
# Earlier channels lacked it, which is why this file used to import the module
# and package from nixpkgs-unstable.
#
# Docker-execution mode (labels referencing "docker://"), not "host" mode -
# jobs run in a fresh container per run, torn down after, isolated from every
# other service on this host. The module auto-detects the podman runtime
# from the label below plus virtualisation.podman.enable (already true here
# - every other nixnuc service is already podman oci-containers) and wires
# up the socket, DOCKER_HOST, and SupplementaryGroups itself.
#
# Jobs get Nix from the official nixos/nix image (pinned to an explicit
# version, not :latest - this is upstream's image, not ours), not a
# custom-built image: Nix itself can pull in whatever else a job needs
# (skopeo for registry pushes, etc.) via `nix run`/`nix shell` at use-time.
#
# This image has no Node.js, which breaks any workflow step using a JS
# GitHub Action (actions/checkout@v4 included - confirmed directly: "node:
# executable file not found in $PATH") since this runner doesn't inject a
# node runtime into the job container the way GitHub's hosted runners do.
# Fix lives in each workflow, not here: a first step does
# `nix profile install nixpkgs#nodejs` (confirmed directly against this
# exact image - lands on /root/.nix-profile/bin, already on this image's
# PATH) before any step that needs a JS action. All steps in a job share
# the same container, so that's enough for the rest of the job too.
{
  addresses,
  config,
  pkgs,
  ...
}:
{
  services = {
    forgejo = {
      enable = true;
      package = pkgs.forgejo;
      database.type = "postgres";
      lfs.enable = true;
      settings = {
        # Add support for actions, based on act: https://github.com/nektos/act
        actions = {
          ENABLED = true;
          DEFAULT_ACTIONS_URL = "github";
        };
        DEFAULT.APP_NAME = "Beantown's Code";
        repository = {
          DEFAULT_PUSH_CREATE_PRIVATE = true;
          ENABLE_PUSH_CREATE_ORG = true;
          ENABLE_PUSH_CREATE_USER = true;
        };
        server = {
          DOMAIN = "git.home.technicalissues.us";
          HTTP_PORT = config.genebean.ports.forgejo.port;
          LANDING_PAGE = "explore";
          # pigate proxies straight to Forgejo's own port, no nginx hop
          # on this side to rewrite the client IP the way nixnuc's own
          # nginx does for everything behind it - without this, Forgejo
          # trusts nothing and its own router log (and anything else
          # that reads the request's IP) shows pigate for every single
          # request. Confirmed live: every line read "for
          # 192.168.23.2:<port>", never the real client.
          REVERSE_PROXY_TRUSTED_PROXIES = addresses.byName.pigate;
          ROOT_URL = "https://git.home.technicalissues.us/";
        };
        # Native brute-force lockout (confirmed via Forgejo's own docs - no
        # fail2ban filter exists or is needed for Forgejo; this is better
        # anyway since it doesn't depend on log scraping at all). Previously
        # unset, meaning this ran on whatever Forgejo's own default is.
        service = {
          DISABLE_REGISTRATION = true;
          LOCKOUT_DURATION = "30m";
          MAX_FAILED_ATTEMPTS = 5;
        };
        session.COOKIE_SECURE = true;
      };
      stateDir = "/orico/forgejo";
    };

    forgejo-runner = {
      instances.nixnuc01 = {
        enable = true;
        settings = {
          server.connections.home = {
            url = config.services.forgejo.settings.server.ROOT_URL;
            # Pre-assigned when the runner was registered via Forgejo's own
            # admin UI (Site Administration -> Actions -> Runners -> Create
            # new runner) - this pairs this process with that specific
            # runner record. Not a secret on its own (the token is the
            # actual credential), but changing it requires a fresh
            # registration either way.
            uuid = "eec3ff2b-d61f-4541-9cee-75e2370616bf";
          };
          runner.labels = [
            "nix:docker://nixos/nix:2.35.2"
          ];
        };
        secrets.server.connections.home.token_url = config.sops.secrets.forgejo_runner_nixnuc01_token.path;
      };
    };

    restic.backups.daily.paths = [
      config.services.forgejo.stateDir
    ];
  };

  sops.secrets.forgejo_runner_nixnuc01_token = {
    restartUnits = [ "forgejo-runner-nixnuc01.service" ];
  };
}
