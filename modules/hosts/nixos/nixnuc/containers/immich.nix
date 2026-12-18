# Immich (photo library) in its own NixOS systemd-nspawn container,
# running nixpkgs' native module together with a PostgreSQL cluster of
# its own. It replaced the unmanaged Docker Compose stack in
# ~/compose-files/immich-app (genebean/dots#834); the one-time data
# migration is in ../immich-cutover.md. Immich Kiosk has its own
# container next to this one (immich-kiosk.nix).
#
# Why a cluster of its own instead of this host's shared PostgreSQL:
# every Immich release pins a VectorChord version (and the extension has
# to be preloaded via shared_preload_libraries), so sharing would tie
# Immich upgrades to every other database on the host and would mean
# restarting the shared cluster (attic, forgejo, nextcloud, ...) just to
# load vchord.so.
#
# Networking: its own address on VLAN 2332 through the br-apps bridge
# (nspawn-addresses.nix, nspawn-network.nix), like star1's containers.
# pigate proxies immich.<home_domain> to that address on port 2283, and
# the container's own firewall opens only that port. Nothing else in
# here listens on the network: PostgreSQL and Redis use unix sockets, and
# machine learning binds to the container's localhost.
#
# Outbound it needs DNS (the UDM) and HTTPS to the internet: machine-
# learning model downloads (Hugging Face) and Immich's new-version check
# (GitHub). OAuth and SMTP are off in Immich's settings; if OAuth via
# Pocket ID is turned on later, the container needs the same
# id.<home_domain> -> pigate pin as star1's grafana container.
{ config, ... }:
let
  addrs = import ./nspawn-addresses.nix;
  # Bind-mounted into the container at the same path. The library stayed
  # where the compose stack kept it (its UPLOAD_LOCATION): ~300G on the
  # orico pool, and restic already backs this path up (default.nix).
  # Immich rewrites the file paths stored in its database by itself on
  # the first start after the location changes (it was
  # /usr/src/app/upload inside the compose container) - see the runbook.
  mediaLocation = "/orico/immich/library";
  # The container's /var/backup/postgresql: postgresqlBackup below
  # writes immich.sql.gz here, and restic picks it up from the host side.
  # This host's own postgresqlBackup no longer covers Immich's database.
  pgBackupHostPath = "/var/backup/immich-postgresql";
  # The container's /var/lib/postgresql: its own ZFS dataset
  # (zfs-datasets.nix), next to the library and apart from the compose
  # stack's old PostgreSQL 14 files in /orico/immich/postgres.
  pgDataHostPath = "/orico/immich/postgresql";
  # Pinned so the owner of the library files (seen from the host as
  # this bare number, since the host has no immich user) can never change
  # under it. Free on the host and far below the 999-downward range the
  # container's own auto-allocated system users take.
  immichId = 900;
  inherit (config.genebean.ports.immich) port;
in
{
  containers.immich = {
    autoStart = true;

    bindMounts = {
      ${mediaLocation} = {
        hostPath = mediaLocation;
        isReadOnly = false;
      };
      "/var/backup/postgresql" = {
        hostPath = pgBackupHostPath;
        isReadOnly = false;
      };
      "/var/lib/postgresql" = {
        hostPath = pgDataHostPath;
        isReadOnly = false;
      };
    };

    config =
      { lib, pkgs, ... }:
      {
        imports = [ ./nspawn-common.nix ];

        networking = {
          # Open to the whole VLAN: pigate's requests arrive through the
          # UDM, the kiosk's straight over the bridge. nixnuc itself can't
          # reach it: the bridge drops container traffic to the host (see
          # nspawn-network.nix).
          firewall.allowedTCPPorts = [ port ];
          interfaces.eth0 = {
            ipv4.addresses = [
              {
                address = addrs.addresses.immich;
                inherit (addrs) prefixLength;
              }
            ];
            # nixnuc's bridge filter only passes frames from this MAC
            # (nspawn-network.nix).
            macAddress = addrs.macAddresses.immich;
          };
        };

        services = {
          immich = {
            enable = true;
            # All IPv4 interfaces, like the compose stack's IMMICH_HOST:
            # pigate and the kiosk reach this from other hosts, so the
            # module's "localhost" default would leave it unreachable.
            host = "0.0.0.0";
            inherit mediaLocation port;
            # settings stays at its null default on purpose: Immich then
            # keeps reading its system settings (OAuth, jobs, storage
            # template, ...) from its own database, where years of web-UI
            # changes already live. Setting anything here would make the
            # whole settings page read-only and replace those values.
            #
            # Database: the module's default - a database and role named
            # "immich" on the PostgreSQL below, peer-authenticated over the
            # unix socket (so no password secret), with pgvector and
            # VectorChord installed and vchord.so preloaded. Redis: its own
            # redis-immich instance on a unix socket. Machine learning runs
            # on the CPU, as it did under compose; its model cache lives in
            # the container's /var/cache/immich.
            #
            # Immich's own nightly database dump (Administration > Settings
            # > Backup, kept in the database's settings) still writes to
            # <mediaLocation>/backups as it did under compose; the module
            # puts this cluster's pg_dumpall on its PATH for it.
          };

          postgresql = {
            # 18: inside Immich's supported range (>= 14, < 20 as of
            # 3.4.2), nixos-26.11's default, and what star1's database
            # container runs. Pinned rather than left to the default so a
            # future channel bump can't switch majors under existing data.
            package = pkgs.postgresql_18;
            # Unix socket only: Immich connects over the socket, so
            # nothing needs the module's default TCP listener on
            # localhost.
            settings.listen_addresses = lib.mkForce "";
          };

          # Runs before this host's 02:00 restic backup (default.nix), which
          # picks the dump up through pgBackupHostPath.
          postgresqlBackup = {
            enable = true;
            databases = [ "immich" ];
            startAt = "*-*-* 23:00:00";
          };
        };

        # Same time zone as the host (Immich's scheduled jobs and backup
        # file names use it; compose ran with TZ=US/Eastern).
        time = { inherit (config.time) timeZone; };

        users = {
          groups.immich.gid = immichId;
          users.immich.uid = immichId;
        };
      };

    hostBridge = addrs.bridge;
    privateNetwork = true;
  };

  services.restic.backups.daily.paths = [ pgBackupHostPath ];

  systemd = {
    # Both are on the orico pool: never start against an empty mountpoint
    # (Immich would fail its folder checks, or worse, write fresh files
    # under it on the root disk; PostgreSQL would initdb a new cluster).
    services."container@immich".unitConfig.RequiresMountsFor = [
      mediaLocation
      pgDataHostPath
    ];
    # nspawn needs every bind-mount source to exist. The data directory is
    # a dataset (zfs-datasets.nix); this one is a plain directory. Numeric
    # postgres uid (71, from nixpkgs' static ids registry, the same inside
    # the container) so this keeps working once the host's own PostgreSQL
    # moves into a container of its own and the host loses that user.
    tmpfiles.rules = [
      "d ${pgBackupHostPath} 0700 ${toString config.ids.uids.postgres} ${toString config.ids.gids.postgres} - -"
    ];
  };
}
