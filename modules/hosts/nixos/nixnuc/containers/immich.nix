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
# (nspawn-network.nix, which also sets up everything the containers on
# that bridge share), like star1's containers. pigate proxies
# immich.<home_domain> to that address on port 2283, and the container's
# own firewall opens only that port. Nothing else in here listens on the
# network: PostgreSQL and Redis use unix sockets, and machine learning
# binds to the container's localhost.
#
# Outbound it needs DNS (the UDM) and HTTPS to the internet: machine-
# learning model downloads (Hugging Face) and Immich's new-version check
# (GitHub). OAuth and SMTP are off in Immich's settings; if OAuth via
# Pocket ID is turned on later, the container needs the same
# id.<home_domain> -> pigate pin as star1's grafana container.
{ config, ... }:
let
  # Bind-mounted into the container at the same path: ~300G on the orico
  # pool. Immich stores absolute paths in its database and rewrites them
  # by itself on the first start after this changes.
  mediaLocation = "/orico/immich/library";
  # The container's /var/lib/postgresql: its own ZFS dataset
  # (zfs-datasets.nix), next to the library.
  pgDataHostPath = "/orico/immich/postgresql";
  # Pinned so the owner of the library files (seen from the host as
  # this bare number, since the host has no immich user) can never change
  # under it. Free on the host and far below the 999-downward range the
  # container's own auto-allocated system users take.
  immichId = 900;
  inherit (config.genebean.ports.immich) port;
in
{
  containers.nn-immich = {
    # The library and the database are on the orico pool. nixos-containers
    # makes the container wait for every bind mount's filesystem
    # (RequiresMountsFor), so it never starts against an empty mountpoint,
    # where Immich could write fresh files on the root disk and PostgreSQL
    # would initdb a new cluster.
    bindMounts = {
      ${mediaLocation} = {
        hostPath = mediaLocation;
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
        # Open to the whole VLAN: pigate's requests arrive through the
        # UDM, the kiosk's straight over the bridge. nixnuc itself can't
        # reach it: the bridge drops container traffic to the host (see
        # nspawn-network.nix).
        networking.firewall.allowedTCPPorts = [ port ];

        services = {
          immich = {
            enable = true;
            # All IPv4 interfaces: pigate and the kiosk reach this from
            # other hosts, so the module's "localhost" default would leave
            # it unreachable.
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
            # on the CPU; its model cache lives in the container's
            # /var/cache/immich.
            #
            # Immich's own nightly dump is this database's only backup, so
            # keep it on (Administration > Settings > Database Dump
            # Settings, stored in the database). It runs at 02:00, keeps
            # 14 dumps in <mediaLocation>/backups, and takes about 20
            # seconds. restic picks them up: its 02:00 timer has a random
            # but fixed delay that puts it at 02:07 on this host, and an
            # unfinished dump is named .tmp until it's complete.
          };

          postgresql = {
            # 18: inside Immich's supported range (>= 14, < 20 as of
            # 3.4.x, but its nightly dump refuses 19), nixos-26.11's
            # default, and what star1's database container runs. Pinned
            # rather than left to the default so a future channel bump
            # can't switch majors under existing data.
            package = pkgs.postgresql_18;
            # Except for listen_addresses, these are the values Immich's
            # own PostgreSQL image sets, tuned for its vector searches and
            # bulk jobs. PostgreSQL's defaults are much smaller (128MB
            # shared_buffers, 4MB work_mem, 1GB max_wal_size).
            settings = {
              autovacuum_analyze_scale_factor = 0.05;
              autovacuum_vacuum_cost_limit = 1000;
              autovacuum_vacuum_scale_factor = 0.1;
              effective_io_concurrency = 200;
              # Unix socket only: Immich connects over the socket, so
              # nothing needs the module's default TCP listener on
              # localhost.
              listen_addresses = lib.mkForce "";
              max_wal_size = "5GB";
              random_page_cost = 1.2;
              shared_buffers = "512MB";
              wal_compression = "on";
              work_mem = "16MB";
            };
          };
        };

        users = {
          groups.immich.gid = immichId;
          users.immich.uid = immichId;
        };
      };
  };

  # Photos and, in its backups folder, the database dumps.
  services.restic.backups.daily.paths = [ mediaLocation ];
}
