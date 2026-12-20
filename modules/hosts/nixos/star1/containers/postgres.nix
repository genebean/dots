# A single shared PostgreSQL instance for star1's observability/AI-
# gateway containers, pulled out into its own nspawn container rather
# than bundled one-per-app (as Grafana's first did) - this host is an
# N150 (weak quad-core, low power budget), and running 2-3 separate
# Postgres clusters each with their own shared_buffers/WAL writer/
# checkpointer/autovacuum launcher is real duplicated overhead compared
# to one cluster with multiple databases. Grafana is the first consumer;
# MLflow and LiteLLM (star1/default.nix's "AI-gateway stack... to
# follow") are expected to become siblings here later - when they do,
# add their ensureDatabases/ensureUsers entries to *this* file (the
# cluster only exists once, even though its client services each run in
# their own separate container) and their container IPs to both
# allowedClientIps below and their own app container's authentication
# line.
{
  addresses,
  config,
  lib,
  pkgs,
  ...
}:
let
  # Every container on br-observe that's allowed to reach Postgres over
  # TCP - deliberately a short explicit list, not the whole /27. Add a
  # new entry here (and a matching services.postgresql.authentication
  # line below, and a bindMount into that container for its own password
  # secret) when MLflow/LiteLLM are actually built.
  allowedClientIps = [
    addresses.byName.star1-grafana
  ];
  pgPort = 5432;
  # Postgres role name -> the sops secret (YAML key) holding its
  # password. One cluster, one shared list - add a pair here (and the
  # corresponding authentication/ensureUsers entries below) when
  # MLflow/LiteLLM need their own role, instead of hand-editing the
  # password-setting script.
  roleSecrets = {
    grafana = "grafana_postgres_password";
  };
  # The same YAML value also gets decrypted into containers/grafana.nix
  # under its own name (to authenticate as this role) - that copy is
  # chowned to grafana's own uid, this one to postgres's, since one
  # host-side file can't satisfy two different consuming uids at once.
  # This is this container's own distinct host-side secret name for
  # each role's password - sops.secrets.<this>.key points back at the
  # same underlying YAML key in roleSecrets.
  hostSecretName = yamlKey: "${yamlKey}_for_postgres";
in
{
  containers.star1-postgres = {
    autoStart = true;

    bindMounts =
      builtins.listToAttrs (
        map (yamlKey: {
          name = "/run/secrets/${yamlKey}";
          value = {
            hostPath = config.sops.secrets.${hostSecretName yamlKey}.path;
            isReadOnly = true;
          };
        }) (builtins.attrValues roleSecrets)
      )
      // {
        # The cluster's actual data, off the host's small NVMe root -
        # same DynamicUser-vs-bind-mount reasoning as every other
        # container here, though postgresql's own NixOS module already
        # uses a static "postgres" user by default, so no DynamicUser
        # override is needed for that part (its uid/gid still get pinned
        # below, for an unrelated reason - secret ownership).
        "/var/lib/postgresql" = {
          hostPath = "/storage/postgres";
          isReadOnly = false;
        };
      };

    config =
      { pkgs, ... }:
      {
        imports = [ ./common.nix ];

        networking = {
          # Deliberately not networking.firewall.allowedTCPPorts (that
          # would open 5432 to the whole br-observe /27, same as every
          # other container on this VLAN could reach it) - a dedicated
          # per-source-IP rule instead, same pattern as nixnuc's own
          # social-reader-mcp-https restriction (default.nix). Layered
          # with the pg_hba authentication restriction below rather than
          # relying on either alone.
          firewall = {
            extraCommands = lib.concatMapStringsSep "\n" (
              ip: "iptables -A nixos-fw -p tcp -s ${ip} --dport ${toString pgPort} -j nixos-fw-accept"
            ) allowedClientIps;
            extraStopCommands = lib.concatMapStringsSep "\n" (
              ip: "iptables -D nixos-fw -p tcp -s ${ip} --dport ${toString pgPort} -j nixos-fw-accept || true"
            ) allowedClientIps;
          };

          interfaces.eth0.ipv4.addresses = [
            {
              address = addresses.byName.star1-postgres;
              inherit (addresses.subnets.observe) prefixLength;
            }
          ];
        };

        services.postgresql = {
          enable = true;

          # Inserted above the module's own default rules (loopback-only
          # for TCP) - one line per allowed app/database pair, scoped to
          # that app's own container IP specifically, not the whole
          # subnet. Add MLflow/LiteLLM's lines here once they exist.
          authentication = ''
            host grafana grafana ${addresses.byName.star1-grafana}/32 scram-sha-256
          '';

          enableTCPIP = true;
          ensureDatabases = [ "grafana" ];
          ensureUsers = [
            {
              name = "grafana";
              ensureDBOwnership = true;
            }
          ];
          package = pkgs.postgresql_18;
        };

        # ensureUsers only ever creates peer-authenticated roles (no
        # password) - TCP/scram auth above needs an actual password set
        # on the role, which NixOS's postgresql module has no declarative
        # option for. Re-applying the same password is a no-op, so this
        # is safe to run on every start, which also means a secret
        # rotation picks up automatically without any extra wiring.
        #
        # LoadCredential + heredoc, not `psql -c "...'$(cat ...)'..."` -
        # the latter puts the plaintext password directly in psql's own
        # argv, readable by any other local user via /proc/<pid>/cmdline
        # for as long as the oneshot runs. Same fix, same reasoning as
        # nixnuc's buzz-postgres-password service
        # (containers/buzz.nix) - LoadCredential's path here points at
        # this container's own bind-mounted /run/secrets/<name> (this
        # container has no sops-nix of its own, so there's no host-side
        # config.sops.secrets.<name>.path to reference the way buzz.nix
        # does; the file's already decrypted and sitting there via
        # bindMounts above). Keyed by role name (unique by construction,
        # roleSecrets is keyed by role) so this scales to more than one
        # role without any changes beyond adding a roleSecrets entry.
        systemd.services.postgresql-set-passwords = {
          after = [ "postgresql.service" ];
          requires = [ "postgresql.service" ];
          script = builtins.concatStringsSep "\n" (
            lib.mapAttrsToList (role: _secretName: ''
              ${pkgs.postgresql_18}/bin/psql -tA <<SQL
              ALTER ROLE ${role} WITH PASSWORD '$(cat "$CREDENTIALS_DIRECTORY/${role}")';
              SQL
            '') roleSecrets
          );
          serviceConfig = {
            # Peer auth over the local Unix socket (default "local all all
            # peer" rule, still in effect since authentication above only
            # adds a line, doesn't lib.mkForce-replace the defaults) -
            # matches the OS user to the postgres superuser role, no
            # password needed for this connection itself.
            Group = "postgres";
            LoadCredential = lib.mapAttrsToList (
              role: secretName: "${role}:/run/secrets/${secretName}"
            ) roleSecrets;
            Type = "oneshot";
            User = "postgres";
          };
          wantedBy = [ "multi-user.target" ];
        };
      };

    hostBridge = "br-observe";
    privateNetwork = true;
    # common.nix runs inside the container's own module tree, which
    # doesn't see the host's module args; this hands it `addresses`.
    specialArgs = { inherit addresses; };
  };

  # Each role's password is decrypted here under its own distinct name
  # (hostSecretName above), separate from containers/grafana.nix's own
  # copy of the identical YAML value - two independently-owned files on
  # disk instead of one world-readable one, since this container's
  # "postgres" user (uid 71, fixed by postgresql's own NixOS module) and
  # grafana's "grafana" user (uid 196, fixed by its own module) can't
  # both own a single file. `key` points each one back at the real
  # secret in the YAML file (sops-nix defaults `key` to the attrset name,
  # which here is the renamed, container-distinct one, not the real
  # YAML key - has to be set explicitly to the yamlKey instead, or this
  # would look up a key by the wrong name and fail to find a secret
  # named "grafana_postgres_password_for_postgres" in the sops file).
  #
  # config.ids.uids.postgres/config.ids.gids.postgres, not
  # config.containers.star1-postgres.config.users.*.postgres.* - uid 71
  # and gid 71 both come from this single static registry
  # (nixos/modules/misc/ids.nix), which postgresql's own module reads
  # from rather than hardcoding a literal, and which is merged into
  # every config tree (host and every container alike) regardless of
  # whether postgresql is even enabled there - so it's reachable
  # directly from this host-level scope, no need to dig into the
  # container's own evaluated config at all.
  sops.secrets = lib.mapAttrs' (
    role: yamlKey:
    lib.nameValuePair (hostSecretName yamlKey) {
      gid = config.ids.gids.postgres;
      key = yamlKey;
      restartUnits = [ "container@star1-postgres.service" ];
      sopsFile = ../../../../shared/secrets.yaml;
      uid = config.ids.uids.postgres;
    }
  ) roleSecrets;
}
