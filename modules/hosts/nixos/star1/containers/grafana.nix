# Migrated from nixnuc (modules/hosts/nixos/nixnuc/monitoring-stack.nix),
# not a fresh install - this container's /var/lib/grafana started from a
# restic restore of nixnuc's existing plugins/provisioning state, and its
# database was pg_restore'd into containers/postgres.nix's shared cluster
# (migration complete and verified; the one-time runbook that covered
# this has been removed).
#
# Database lives in the separate, shared star1-postgres container
# (containers/postgres.nix), not bundled here - see that file's own
# comment for why (N150 host, avoiding redundant Postgres clusters once
# MLflow/LiteLLM join it too). Connects over TCP/scram auth rather than a
# local Unix socket as a result; same blast-radius reasoning as
# victorialogs.nix for running Grafana itself in its own nspawn container.
{
  addresses,
  config,
  lib,
  ...
}:
let
  home_domain = "home.technicalissues.us";
  inherit (config.genebean.ports.grafana) port;
  # Captured by closure, same reasoning as victorialogs.nix - the
  # container's own module tree doesn't inherit config.genebean.ports,
  # so these can't be read from inside containers.star1-grafana.config
  # below; both are needed there for datasource URLs.
  victorialogsPort = config.genebean.ports.victorialogs.port;
  victoriametricsPort = config.genebean.ports.victoriametrics.port;
  # Single source for every secret this container needs bind-mounted at
  # /run/secrets/<name> - add a name here once instead of a bindMounts
  # entry plus a sops.secrets entry separately below.
  secretNames = [
    "grafana_oauth_client_id"
    "grafana_oauth_client_secret"
    # Same underlying value also decrypted separately in
    # containers/postgres.nix (own name, own ownership there - see its
    # sops.secrets comment for why), which uses it to set the role's
    # password - this side uses it to authenticate as that role.
    "grafana_postgres_password"
    "grafana_secret_key"
    "logshipper_victorialogs_pw"
    "tempo_basic_auth_pw"
  ];
in
{
  containers.star1-grafana = {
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
        # Grafana's dataDir (plugins/provisioning/session state), off the
        # host's small NVMe root - same DynamicUser-vs-bind-mount
        # reasoning as victorialogs.nix. The database itself lives in
        # containers/postgres.nix now, not here.
        "/var/lib/grafana" = {
          hostPath = "/storage/grafana";
          isReadOnly = false;
        };
      };

    config =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        # The actual dashboard JSON lives in git
        # (grafana-files/dashboards/*.json) and lands here as a real
        # symlink into the store via environment.etc, same pattern as
        # alert-rules.yaml below - but unlike that file, this directory
        # is also handed to Grafana as a *watched* provisioning path
        # (provision.dashboards below), so it's fine to additionally
        # drop an untracked *.json file here by hand (e.g. via `machinectl
        # shell`) for fast visual iteration before committing the real
        # one - NixOS's /etc activation only ever touches the specific
        # paths it declares, it won't delete files it didn't create.
        environment.etc = {
          "grafana-dashboards/host-overview.json".source = ./grafana-files/dashboards/host-overview.json;
          "grafana-dashboards/nginx-access-analytics.json".source =
            ./grafana-files/dashboards/nginx-access-analytics.json;
        };

        imports = [ ./common.nix ];

        networking = {
          # Split DNS: this container's own OIDC token-exchange calls to
          # Pocket ID need to land deterministically on pigate's DMZ
          # address rather than racing a hairpin NAT round-trip back
          # through the public IP - same reasoning, and same target, as
          # nixnuc's own id.home.technicalissues.us pin
          # (nixnuc/default.nix). Requires a UniFi firewall allow from
          # this VLAN (br-observe, 192.168.23.96/27) to pigate's DMZ
          # (192.168.23.2) on 443 - not previously needed, since nothing
          # on this VLAN had to reach pigate directly before.
          #
          # tempo.${home_domain} needs the identical pin, same reasoning -
          # the Tempo datasource below (url) now goes out through pigate's
          # dedicated tempo vhost (pigate/default.nix) rather than
          # star1-tempo's own VLAN address directly, so it's a second
          # consumer of that same already-open VLAN-to-DMZ firewall path,
          # not a new one.
          extraHosts = ''
            ${addresses.byName.pigate} id.${home_domain}
            ${addresses.byName.pigate} tempo.${home_domain}
          '';
          firewall.allowedTCPPorts = [ port ];
          interfaces.eth0.ipv4.addresses = [
            {
              address = addresses.byName.star1-grafana;
              inherit (addresses.subnets.observe) prefixLength;
            }
          ];
        };

        services = {
          grafana = {
            enable = true;

            declarativePlugins = with pkgs.grafanaPlugins; [
              # nixos-26.11 split Grafana's built-in datasources out into
              # plugins for users of declarativePlugins; the Tempo datasource
              # provisioned below needs this one.
              tempo
              victoriametrics-logs-datasource
              victoriametrics-metrics-datasource
            ];

            provision = {
              # To add more rules: create them in Grafana UI, then export
              # via Alerting -> Alert rules -> Export rules (YAML format).
              alerting.rules.path = ./grafana-files/alert-rules.yaml;

              # Watches /etc/grafana-dashboards (environment.etc above) -
              # picks up both the git-tracked dashboard(s) and anything
              # dropped there by hand, no Grafana restart needed.
              dashboards.settings = {
                apiVersion = 1;
                providers = [
                  {
                    folder = "Monitoring";
                    name = "default";
                    options.path = "/etc/grafana-dashboards";
                    type = "file";
                    updateIntervalSeconds = 10;
                  }
                ];
              };

              datasources.settings.datasources = [
                {
                  access = "proxy";
                  isDefault = true;
                  name = "VictoriaMetrics";
                  type = "victoriametrics-metrics-datasource";
                  uid = "VictoriaMetrics"; # Referenced by alert-rules.yaml - must not change
                  # Same host, different container, both on br-observe.
                  url = "http://${addresses.byName.star1-victoriametrics}:${toString victoriametricsPort}";
                }
                {
                  access = "proxy";
                  basicAuth = true;
                  basicAuthUser = "logshipper";
                  name = "VictoriaLogs";
                  secureJsonData.basicAuthPassword = "$__file{/run/secrets/logshipper_victorialogs_pw}";
                  type = "victoriametrics-logs-datasource";
                  uid = "VictoriaLogs";
                  # star1-victorialogs, same VLAN - unchanged by this move.
                  url = "http://${addresses.byName.star1-victorialogs}:${toString victorialogsPort}";
                }
                {
                  access = "proxy";
                  basicAuth = true;
                  # Matches the fixed htpasswd username tempo.nix's nginx
                  # layer was provisioned with - Tempo's own module has
                  # no auth option to match the way VictoriaLogs' does,
                  # so this authenticates against the nginx reverse-proxy
                  # layer in front of it instead (tempo.nix).
                  basicAuthUser = "tempo";
                  # Confirmed live, 2026-12-14: Grafana's built-in Tempo
                  # datasource's gRPC client (used for TraceQL search/
                  # metrics streaming, and the "tags"/"tag-values" resource
                  # calls behind the query builder's autocomplete) requires
                  # TLS whenever basic auth is set, even though the plain
                  # HTTP REST calls (search, trace fetch, tags) work fine
                  # over http:// - a known Grafana behavior/bug (grafana/
                  # grafana#111770, #122672). The url below now goes
                  # through pigate's own tempo.${home_domain} vhost (real
                  # Let's Encrypt cert, same pattern as monitoring.${home_domain}),
                  # not star1-tempo's VLAN address directly, specifically
                  # to satisfy this - a plain VLAN-internal "disable
                  # streaming" fix was tried first and worked, but genuine
                  # TLS end-to-end was worth the one-time pigate vhost
                  # setup to get real streaming/autocomplete working.
                  jsonData = {
                    # Node graph is the UI toggle for the same underlying
                    # service-graphs metrics as serviceMap below - no
                    # separate backend cost, just a display option.
                    nodeGraph.enabled = true;
                    # Points the Service graph panel at the datasource
                    # actually holding the metrics Tempo's metrics-generator
                    # writes (tempo.nix's own span-metrics/service-graphs
                    # processors, remote-written to VictoriaMetrics) -
                    # without this, the generated metrics exist but Grafana
                    # has no way to know which datasource to read them back
                    # from for this one panel.
                    serviceMap.datasourceUid = "VictoriaMetrics";
                    streamingEnabled = {
                      metrics = true;
                      search = true;
                    };
                  };
                  name = "Tempo";
                  secureJsonData.basicAuthPassword = "$__file{/run/secrets/tempo_basic_auth_pw}";
                  type = "tempo";
                  uid = "Tempo";
                  # Resolves to pigate's DMZ address via extraHosts above,
                  # not the public IP - same split-DNS reasoning as id.${home_domain}.
                  url = "https://tempo.${home_domain}";
                }
              ];
            };

            settings = {
              alerting.enabled = false;

              auth.disable_login_form = false;

              "auth.generic_oauth" = {
                enabled = true;

                allow_assign_grafana_admin = true;
                allow_sign_up = true;
                auth_style = "AutoDetect";
                # Hardcoded, not config.services.pocket-id.settings.APP_URL -
                # pocket-id itself runs on nixnuc, not in this container's
                # module tree, so that option path doesn't resolve here.
                auth_url = "https://id.${home_domain}/authorize";
                auto_login = true;
                client_id = "$__file{/run/secrets/grafana_oauth_client_id}";
                client_secret = "$__file{/run/secrets/grafana_oauth_client_secret}";
                email_attribute_name = "email:primary";
                email_attribute_path = "email";
                login_attribute_path = "preferred_username";
                name = "Pocket ID";
                name_attribute_path = "display_name";
                role_attribute_path = "contains(groups[*], 'grafana_super_admin') && 'GrafanaAdmin' || contains(groups[*], 'grafana_admin') && 'Admin' || contains(groups[*], 'grafana_editor') && 'Editor' || 'Viewer'";
                role_attribute_strict = false;
                scopes = "openid email profile groups";
                skip_org_role_sync = false;
                tls_skip_verify_insecure = false;
                token_url = "https://id.${home_domain}/api/oidc/token";
                use_pkce = true;
                use_refresh_token = false;
              };

              database = {
                host = addresses.byName.star1-postgres; # port 5432
                name = "grafana";
                password = "$__file{/run/secrets/grafana_postgres_password}";
                type = "postgres";
                user = "grafana";
              };

              security.secret_key = "$__file{/run/secrets/grafana_secret_key}";

              server = {
                domain = "monitoring.${home_domain}";
                http_addr = "0.0.0.0";
                http_port = port;
                root_url = "https://monitoring.${home_domain}/grafana/";
                serve_from_sub_path = true;
              };

              unified_alerting.enabled = true;
            };
          };
        };

        # No after/requires on postgresql.service here - the database is
        # in a separate container now (containers/postgres.nix), and
        # there's no systemd dependency path across that boundary (same
        # "can't express this" limitation documented in victorialogs.nix
        # for restartUnits). Grafana's own startup retries its DB
        # connection and systemd restarts it on failure, so this
        # resolves itself once star1-postgres is up - both autoStart at
        # boot around the same time regardless.
        systemd.services.grafana.serviceConfig.DynamicUser = lib.mkForce false;

        # Group gid pinned - sops-nix's secret ownership below needs a
        # stable number to chown to (see that comment for why
        # owner="grafana" can't work at all: the host has no "grafana"
        # user, only this container does, and sops-install-secrets
        # resolves owner/group by NAME on the host via a plain NSS
        # lookup with no numeric fallback). The user's own uid doesn't
        # need pinning here the same way - NixOS's grafana module already
        # hardcodes uid = 196 itself (confirmed live and via its own
        # source, nixos/modules/services/monitoring/grafana.nix);
        # sops.secrets below references that existing constant directly.
        users.groups.grafana.gid = 999;
      };

    hostBridge = "br-observe";
    privateNetwork = true;
    # common.nix runs inside the container's own module tree, which
    # doesn't see the host's module args; this hands it `addresses`.
    specialArgs = { inherit addresses; };
  };

  # Decrypted on the host, bind-mounted in above - this container has no
  # sops-nix of its own (same pattern as victorialogs.nix). In
  # modules/shared/secrets.yaml for now, not star1's own secrets.yaml.
  #
  # uid/gid, not owner/group: Grafana's own $__file{} mechanism reads
  # these directly, as the container's own "grafana" user (no
  # LoadCredential involved, unlike victorialogs.nix's
  # basicAuthPasswordFile, which is a NixOS-module-level option that
  # handles this itself) - and sops-install-secrets resolves owner/group
  # by NAME on the HOST via a plain NSS lookup with no numeric fallback
  # (confirmed in its own source, pkgs/sops-install-secrets/main.go's
  # validateOwner calling user.Lookup(owner) unconditionally - see
  # hermes-agents.nix for the same finding first). The host has no
  # "grafana" user at all, only this container does; owner = "grafana"
  # fails activation outright ("unknown user grafana"). uid/gid chown by
  # number directly, even when the name doesn't exist on the host -
  # exactly this case. Confirmed this was a real, live bug, not just a
  # theoretical one, before this fix: `grafana` (uid 196, NixOS's own
  # grafana module default) got Permission Denied reading its own OAuth
  # secret under the previous owner-less (root:root 0400) default.
  #
  # grafana_postgres_password's *own* YAML value also gets decrypted a
  # second time in containers/postgres.nix, under a different name
  # (sops.secrets there uses `key` to point back at this same value) -
  # that copy is chowned to postgres's uid instead, since one host-side
  # file can't satisfy two containers' different consuming uids at once.
  sops.secrets = lib.genAttrs secretNames (_: {
    # gid 999 comes from this file's own pin above (users.groups.grafana.gid),
    # not NixOS's grafana module - unlike uid 196 below, grafana's gid isn't
    # a registry-backed constant (nixos/modules/misc/ids.nix has it commented
    # out as unused), so there's no config.ids.gids.grafana to read instead.
    # Read back from the container's own evaluated config so this stays in
    # sync automatically if that pin above ever changes.
    gid = config.containers.star1-grafana.config.users.groups.grafana.gid;
    restartUnits = [ "container@star1-grafana.service" ];
    sopsFile = ../../../../shared/secrets.yaml;
    # config.ids.uids.grafana, not
    # config.containers.star1-grafana.config.users.users.grafana.uid - uid
    # 196 comes from this single static registry (nixos/modules/misc/ids.nix),
    # which NixOS's grafana module reads from rather than hardcoding a
    # literal, and which is merged into every config tree (host and every
    # container alike) regardless of whether grafana is even enabled there -
    # so it's reachable directly from this host-level scope, no need to dig
    # into the container's own evaluated config at all.
    uid = config.ids.uids.grafana;
  });
}
