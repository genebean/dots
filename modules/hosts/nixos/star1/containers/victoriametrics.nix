# Migrated from nixnuc (modules/hosts/nixos/nixnuc/monitoring-stack.nix),
# not a fresh install - this container's /var/lib/victoriametrics started
# from a restic restore of nixnuc's historical time-series data (migration
# complete and verified; the one-time runbook that covered this has been
# removed). Same blast-radius reasoning as victorialogs.nix for running
# this in its own nspawn container rather than flat on the host.
#
# vmagent is colocated here (as it was on nixnuc) to scrape Home
# Assistant and Uptime Kuma - neither target has anything to do with
# nixnuc's own hardware, so they move with VictoriaMetrics rather than
# staying behind on nixnuc's vmagent, which now only scrapes nixnuc's own
# node/nginx/cadvisor exporters and remote-writes those out through
# pigate like every other fleet host.
{
  addresses,
  config,
  lib,
  ...
}:
let
  # Captured by closure - containers.<name>.config is a separate module
  # tree that doesn't inherit the host's genebean.ports option (see
  # victorialogs.nix's identical comment).
  inherit (config.genebean.ports.victoriametrics) port;
  # Single source for every secret this container needs bind-mounted at
  # /run/secrets/<name> - add a name here once instead of a bindMounts
  # entry plus a sops.secrets entry separately below.
  secretNames = [
    "home_assistant_token"
    "uptimekuma_grafana_api_key"
  ];
in
{
  containers.star1-victoriametrics = {
    autoStart = true;

    bindMounts =
      builtins.listToAttrs (
        map (name: {
          name = "/run/secrets/${name}";
          value = {
            hostPath = config.sops.secrets.${name}.path;
            isReadOnly = true;
          };
        }) secretNames
      )
      // {
        # Migrated historical data, off the host's small NVMe root and
        # onto the replicated bulk storage (disk-config.nix's
        # victoriametrics subvolume) - same DynamicUser-vs-bind-mount
        # reasoning as victorialogs.nix's /var/lib/victorialogs.
        "/var/lib/victoriametrics" = {
          hostPath = "/storage/victoriametrics";
          isReadOnly = false;
        };
      };

    config =
      { lib, pkgs, ... }:
      {
        imports = [ ./common.nix ];

        networking = {
          firewall.allowedTCPPorts = [ port ];
          interfaces.eth0.ipv4.addresses = [
            {
              address = addresses.byName.star1-victoriametrics;
              inherit (addresses.subnets.observe) prefixLength;
            }
          ];
        };

        services = {
          victoriametrics = {
            enable = true;
            package = pkgs.victoriametrics;
            # The default is only 1 month. Matches victorialogs.nix.
            retentionPeriod = "2y";
            stateDir = "victoriametrics"; # module adds /var/lib/ prefix
          };

          vmagent = {
            enable = true;
            package = pkgs.victoriametrics;

            prometheusConfig = {
              global.scrape_interval = "15s";

              scrape_configs = [
                # Home Assistant metrics
                {
                  job_name = "homeassistant";
                  scrape_interval = "30s";
                  metrics_path = "/api/prometheus";
                  static_configs = [
                    { targets = [ "${addresses.byName.home-assistant}:8123" ]; }
                  ];
                  bearer_token_file = "/run/secrets/home_assistant_token";
                  relabel_configs = [
                    {
                      target_label = "instance";
                      replacement = "homeassistant";
                    }
                  ];
                }

                # Uptime Kuma metrics
                {
                  job_name = "uptimekuma";
                  scheme = "https";
                  scrape_interval = "30s";
                  static_configs = [
                    { targets = [ "utk.technicalissues.us" ]; }
                  ];
                  basic_auth = {
                    password_file = "/run/secrets/uptimekuma_grafana_api_key";
                    username = "unused";
                  };
                  metric_relabel_configs = [
                    {
                      source_labels = [ "monitor_hostname" ];
                      regex = "^null$";
                      replacement = "";
                      target_label = "monitor_hostname";
                    }
                    {
                      source_labels = [ "monitor_port" ];
                      regex = "^null$";
                      replacement = "";
                      target_label = "monitor_port";
                    }
                    {
                      source_labels = [ "monitor_url" ];
                      regex = "https:\/\/";
                      replacement = "";
                      target_label = "monitor_url";
                    }
                  ];
                }
              ];
            };

            # Local write, not out through pigate - both services are
            # colocated in this container.
            remoteWrite.url = "http://127.0.0.1:${toString port}/api/v1/write";

            extraArgs = [
              "-remoteWrite.flushInterval=10s"
              "-remoteWrite.maxDiskUsagePerURL=1GB"
              "-promscrape.suppressScrapeErrors"
              "-promscrape.dropOriginalLabels=false"
            ];
          };
        };

        # See victorialogs.nix's bindMounts comment for why DynamicUser
        # needs to be off for any service with an externally bind-mounted
        # StateDirectory.
        systemd.services.victoriametrics.serviceConfig = {
          DynamicUser = lib.mkForce false;
          Group = "victoriametrics";
          User = "victoriametrics";
        };

        # vmagent's uid/gid is pinned, not left to isSystemUser's own
        # auto-allocation - sops-nix's secret ownership below needs a
        # stable number to chown to (see that comment for why).
        # victoriametrics itself doesn't read any secrets, so it's left
        # unpinned. 990, not 999 (tried first) - this container already
        # has baseline system accounts at 996-999 (vmagent's own
        # pre-pin auto-allocation, victoriametrics, systemd-oom, nscd),
        # confirmed live via `cat /etc/passwd`/`cat /etc/group` after
        # `usermod -u 999 vmagent` failed outright ("UID '999' already
        # exists") despite no Nix-level conflict being reported - that
        # pin had silently never taken effect, since NixOS won't
        # force-reassign an already-existing system user's uid on a
        # plain reactivation, and only surfaces as a real conflict when
        # something actually tries to use the number at runtime.
        users = {
          groups = {
            victoriametrics = { };
            vmagent.gid = 990;
          };
          users = {
            victoriametrics = {
              group = "victoriametrics";
              isSystemUser = true;
            };
            vmagent = {
              group = "vmagent";
              isSystemUser = true;
              uid = 990;
            };
          };
        };
      };

    hostBridge = "br-observe";
    privateNetwork = true;
    # common.nix runs inside the container's own module tree, which
    # doesn't see the host's module args; this hands it `addresses`.
    specialArgs = { inherit addresses; };
  };

  # Decrypted on the host, bind-mounted in above - this container has no
  # sops-nix of its own (same pattern as victorialogs.nix).
  #
  # uid/gid, not owner/group: vmagent reads these directly via
  # bearer_token_file/password_file (plain CLI flags vmagent itself
  # resolves at runtime, no LoadCredential involved) - and
  # sops-install-secrets resolves owner/group by NAME on the HOST via a
  # plain NSS lookup with no numeric fallback (see grafana.nix's identical
  # comment, and hermes-agents.nix for the original finding). The host has
  # no "vmagent" user at all, only this container does; owner = "vmagent"
  # fails activation outright. uid/gid chown by number directly, even
  # when the name doesn't exist on the host - exactly this case. Confirmed
  # this exact failure mode live for grafana.nix's identical pattern
  # (`grafana` got Permission Denied reading its own secret) before that
  # fix - applying the same uid/gid fix here pre-emptively.
  sops.secrets = lib.genAttrs secretNames (_: {
    # Read back from the container's own evaluated config rather than
    # duplicating the 990 literal set on vmagent's user/group above -
    # containers.<name>.config is a readable nested option value from
    # this (outer) scope.
    gid = config.containers.star1-victoriametrics.config.users.groups.vmagent.gid;
    restartUnits = [ "container@star1-victoriametrics.service" ];
    sopsFile = ../../../../shared/secrets.yaml;
    uid = config.containers.star1-victoriametrics.config.users.users.vmagent.uid;
  });
}
