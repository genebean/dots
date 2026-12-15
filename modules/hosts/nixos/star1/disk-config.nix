# by-id paths, not /dev/sda - the boot USB installer itself shows up as a
# separate disk and must never be a disko target (confirmed via lsblk on the
# live installer).
#
# bcachefs root on the NVMe: same pattern as tcan-left, same installer
# image. Three subvolumes, not a flat root - see tcan-left/disk-config.nix
# for the full reasoning (nix/root/var-lib split chosen for future snapshot
# boundaries). /home stays under the root subvolume for the same reason
# given there: this is a services host, not a desktop, so /home/gene is
# almost entirely reproducible (home-manager, sops-recoverable SSH keys).
#
# No separate swap partition - zramSwap.nix handles memory pressure,
# consistent with tcan-left.
#
# The two TEAM 1.9TB SATA drives are a second bcachefs filesystem
# ("storage", not "rpool" - that name means *root* pool by ZFS convention,
# which this isn't; not host-prefixed either, since unlike nixnuc's "orico"
# - named after an external enclosure brand - these are plain internal
# bays), replicated across both devices (--replicas=2) for the same
# single-drive-failure tolerance a ZFS mirror gave. Originally a mirrored
# ZFS pool - switched to bcachefs because zfs and the out-of-tree bcachefs
# DKMS module (see default.nix's kernelPackages comment) want different
# kernel lines, and running both on one host isn't possible. No data to
# preserve on the old pool, so this was a straight reformat, not a
# migration. No subvolumes pre-created beyond the one below - more get
# added (via a small systemd oneshot, same shape as nixnuc's
# zfs-datasets.nix) once this host's observability role is further along.
{ lib, ... }:
{
  disko.devices = {
    bcachefs_filesystems = {
      main = {
        extraFormatArgs = [ "--compression=zstd" ];
        subvolumes = {
          "subvolumes/nix" = {
            mountpoint = "/nix";
          };
          "subvolumes/root" = {
            mountpoint = "/";
          };
          "subvolumes/var-lib" = {
            mountpoint = "/var/lib";
          };
        };
        type = "bcachefs_filesystem";
      };

      storage = {
        extraFormatArgs = [
          "--compression=zstd"
          "--replicas=2"
        ];
        subvolumes = {
          "subvolumes/storage" = {
            mountpoint = "/storage";
          };
          # Grafana's own dataDir (plugins/provisioning/session state, not
          # its database - see postgres below), bind-mounted into
          # star1-grafana at /var/lib/grafana (containers/grafana.nix).
          #
          # Nested under "subvolumes/storage" rather than a true top-level
          # sibling (unlike victorialogs below) - a true sibling can only
          # be created via a bare, unmounted-filesystem mount, which
          # collides (EBUSY) with /storage and /storage/victorialogs
          # already being live-mounted. Nesting under the already-mounted
          # parent subvolume instead works with zero downtime - confirmed
          # 2026-11-29, see bcachefs-subvolumes.nix's comment for the full
          # story. Created and verified by hand this same night; postgres
          # and victoriametrics below are instead created automatically by
          # that file, so no subvolume here ever needs hand-creation again.
          "subvolumes/storage/grafana" = {
            mountpoint = "/storage/grafana";
          };
          # The shared Postgres cluster (containers/postgres.nix) backing
          # Grafana today, and expected to pick up MLflow/LiteLLM as
          # siblings later - one cluster, not one per app, deliberately
          # (see that file's comment). Grafana's data migrated via
          # pg_dump/pg_restore (not a raw data-directory copy - nixnuc
          # runs postgresql_16, this is postgresql_18). Nested under
          # "subvolumes/storage" - see the grafana entry above for why.
          "subvolumes/storage/postgres" = {
            mountpoint = "/storage/postgres";
          };
          # Tempo's trace blocks/WAL, bind-mounted into the star1-tempo
          # container at /var/lib/tempo (containers/tempo.nix) - same
          # reasoning as the grafana entry above for why it's nested
          # under "subvolumes/storage" rather than a true top-level
          # sibling.
          "subvolumes/storage/tempo" = {
            mountpoint = "/storage/tempo";
          };
          # victorialogs' actual data dir, bind-mounted into the
          # star1-victorialogs container at /var/lib/victorialogs
          # (containers/victorialogs.nix) - off the small NVMe root and
          # onto the replicated bulk storage instead, same reasoning as a
          # dedicated ZFS dataset would have given it. Originally a true
          # top-level sibling (retrofitted in after initial provisioning,
          # less cleanly than the entries above) - migrated in place to
          # nest under "subvolumes/storage" instead, 2026-11-29, so it's
          # covered by the same idempotent creation oneshot
          # (bcachefs-subvolumes.nix) as grafana/postgres/victoriametrics.
          # Data copied across via a stop-container/rsync/recreate-
          # subvolume/rsync-back sequence, not disko - see that file's own
          # comment for why this one subvolume couldn't just be declared
          # and left for the oneshot to create fresh.
          "subvolumes/storage/victorialogs" = {
            mountpoint = "/storage/victorialogs";
          };
          # VictoriaMetrics' time-series data, bind-mounted into
          # star1-victoriametrics at /var/lib/victoriametrics
          # (containers/victoriametrics.nix) - migrated from nixnuc, not a
          # fresh install, so this needs to exist before that container's
          # first restic restore. Nested under "subvolumes/storage" - see
          # the grafana entry above for why.
          "subvolumes/storage/victoriametrics" = {
            mountpoint = "/storage/victoriametrics";
          };
        };
        type = "bcachefs_filesystem";
      };
    };

    disk = {
      disk1 = {
        content = {
          partitions = {
            esp = {
              content = {
                format = "vfat";
                mountOptions = [ "umask=0077" ];
                mountpoint = "/boot";
                type = "filesystem";
              };
              name = "ESP";
              size = "1G";
              type = "EF00";
            };
            root = {
              content = {
                filesystem = "main";
                # disko always emits `--label=${label}` to `bcachefs format`
                # regardless of device count; a genuinely empty `--label=`
                # makes bcachefs-tools fail with "error creating disk path:
                # Invalid argument (os error 22)" - a non-empty label is
                # required even for a single-disk filesystem.
                label = "main.disk1";
                type = "bcachefs";
              };
              name = "root";
              size = "100%";
            };
          };
          type = "gpt";
        };
        device = "/dev/disk/by-id/nvme-TS128GMTE110S_G986528553";
        type = "disk";
      };

      disk2 = {
        content = {
          partitions.storage = {
            content = {
              filesystem = "storage";
              label = "storage.disk2";
              type = "bcachefs";
            };
            size = "100%";
          };
          type = "gpt";
        };
        device = "/dev/disk/by-id/ata-TEAM_T2532TB_TPBF2401240030201870";
        type = "disk";
      };

      disk3 = {
        content = {
          partitions.storage = {
            content = {
              filesystem = "storage";
              label = "storage.disk3";
              type = "bcachefs";
            };
            size = "100%";
          };
          type = "gpt";
        };
        device = "/dev/disk/by-id/ata-TEAM_T2532TB_TPBF2401240030200343";
        type = "disk";
      };
    };
  };

  # disko's bcachefs_filesystem type hardcodes neededForBoot = true on
  # every mounted subvolume (lib/types/bcachefs_filesystem.nix) - unlike
  # the zpool type this "storage" filesystem used to use, which never set
  # this at all. Without these overrides, a problem assembling this
  # bulk-storage filesystem (both drives, not just one - replicas=2
  # tolerates a single failed device) would now block star1 from booting
  # at all, same as if root itself failed to mount. Neither mountpoint is
  # needed for the system to come up, so neither should be able to stop
  # it from doing so. These are regular NixOS option overrides, evaluated
  # on every build/boot same as disko.devices above - not something that
  # only takes effect during an explicit disko provisioning run.
  fileSystems = {
    "/storage".neededForBoot = lib.mkForce false;
    "/storage/grafana".neededForBoot = lib.mkForce false;
    "/storage/postgres".neededForBoot = lib.mkForce false;
    "/storage/tempo".neededForBoot = lib.mkForce false;
    "/storage/victorialogs".neededForBoot = lib.mkForce false;
    "/storage/victoriametrics".neededForBoot = lib.mkForce false;
  };
}
