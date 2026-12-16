{
  config,
  lib,
  pkgs,
  username,
  ...
}:
let
  cfg = config.home-manager.users.${username}.genebean.services.restic;
  # Reuses the same cache the module-generated restic-backups-daily.service
  # already maintains at /var/cache/restic-backups-daily (its own
  # CacheDirectory), rather than each raw unit below getting no cache at
  # all - confirmed on nixnuc: without RESTIC_CACHE_DIR, restic falls back
  # to "unable to locate cache directory: neither $XDG_CACHE_HOME nor
  # $HOME are defined" and warns "running prune without a cache, this may
  # be very slow!" - restic-fleet-prune was still stuck on the read-only
  # scan phase 5+ hours in when this was caught. Each unit below also
  # declares its own CacheDirectory (same name) rather than relying on
  # restic-backups-daily.service having already run first to create it -
  # CacheDirectory is idempotent, so multiple units declaring the same one
  # just share it safely.
  resticEnv = {
    RESTIC_REPOSITORY_FILE = config.sops.secrets.restic_repo.path;
    RESTIC_PASSWORD_FILE = config.sops.secrets.restic_password.path;
    RESTIC_CACHE_DIR = "/var/cache/restic-backups-daily";
  };
in
{
  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pkgs.restic ];

    sops.secrets = {
      restic_env.sopsFile = ../../../shared/secrets.yaml;
      restic_repo.sopsFile = ../../../shared/secrets.yaml;
      restic_password.sopsFile = ../../../shared/secrets.yaml;
    };

    services.restic.backups.daily = {
      initialize = true;
      environmentFile = config.sops.secrets.restic_env.path;
      repositoryFile = config.sops.secrets.restic_repo.path;
      passwordFile = config.sops.secrets.restic_password.path;
      extraBackupArgs = [ "--retry-lock 2h" ];
      # Deliberately no pruneOpts - the module always bundles that into
      # `forget --prune`, and prune is a whole-repo operation. See
      # restic-forget-daily below for the cheap, host-scoped replacement.

      # Every host sharing this one B2 repo used the module's own default
      # OnCalendar = "daily" (midnight) with no stagger at all - confirmed
      # live, 2026-10-18: tcan-left's run collided with another host's and
      # failed outright (the pre-start init-check script hits the backend's
      # exclusive lock and aborts; it has no retry logic of its own, unlike
      # --retry-lock above which only covers the main backup command once
      # it's actually running). FixedRandomDelay derives the offset from
      # the machine ID + timer unit name, so it's stable across every
      # firing and unique per host - Puppet's fqdn_rand() for the same
      # purpose, no manual per-host time to maintain as hosts come and go.
      # 3h ceiling keeps every host's run well clear of restic-fleet-prune's
      # own 04:00 start below. Each field individually mkDefault, not the
      # whole set - nixnuc's own default.nix already sets OnCalendar to its
      # own deliberately-chosen time (a plain, non-default definition, so it
      # wins outright); it still gets FixedRandomDelay layered on top of
      # that chosen hour as extra margin, same as everyone else.
      timerConfig = {
        OnCalendar = lib.mkDefault "daily";
        Persistent = lib.mkDefault true;
        RandomizedDelaySec = lib.mkDefault "3h";
        FixedRandomDelay = lib.mkDefault true;
      };
    };

    systemd = {
      # Every job below takes the shared repo's exclusive lock (forget,
      # prune), and every host runs the same jobs against that one repo.
      # They used to fire at exactly 00:00 on every host (startAt =
      # "daily", no stagger, no lock retry), so all but one failed every
      # night with "repo already locked, waiting up to 0s" - the same
      # collision the backup timer above hit on 2026-10-18, but never
      # fixed for these. Each now waits for the lock (--retry-lock) and
      # gets its own stable per-host offset (timers below).
      services = {
        restic-forget-daily = {
          description = "Forget old restic snapshots for this host only (cheap - no prune)";
          after = [ "restic-backups-daily.service" ];
          wants = [ "network-online.target" ];
          serviceConfig = {
            Type = "oneshot";
            EnvironmentFile = config.sops.secrets.restic_env.path;
            CacheDirectory = "restic-backups-daily";
            CacheDirectoryMode = "0700";
          };
          environment = resticEnv;
          script = ''
            ${lib.getExe pkgs.restic} forget --retry-lock 2h \
              --host ${config.networking.hostName} \
              --keep-daily 7 --keep-weekly 5 --keep-monthly 6 --keep-tag pre-reinstall
          '';
          startAt = "daily";
        };

        # Deliberately host-UNscoped: this is the fleet-wide safety net
        # for pre-reinstall tags, including from a host that's since been
        # fully decommissioned and can no longer run its own forget.
        restic-forget-pre-reinstall-backstop = {
          description = "Fleet-wide backstop: expire any pre-reinstall-tagged snapshot older than 1y, any host (cheap - no prune)";
          serviceConfig = {
            Type = "oneshot";
            EnvironmentFile = config.sops.secrets.restic_env.path;
            CacheDirectory = "restic-backups-daily";
            CacheDirectoryMode = "0700";
          };
          environment = resticEnv;
          script = ''
            ${lib.getExe pkgs.restic} forget --retry-lock 2h --tag pre-reinstall --keep-within 1y
          '';
          startAt = "daily";
        };
      }
      // lib.optionalAttrs cfg.enablePruneJob {
        restic-fleet-prune = {
          description = "Reclaim space for the whole shared restic repo (all hosts' data) - the one place this runs fleet-wide";
          after = [ "restic-forget-daily.service" ]; # best-effort ordering only - prune is always safe regardless of timing, this just makes it more effective
          serviceConfig = {
            Type = "oneshot";
            EnvironmentFile = config.sops.secrets.restic_env.path;
            CacheDirectory = "restic-backups-daily";
            CacheDirectoryMode = "0700";
          };
          environment = resticEnv;
          script = "${lib.getExe pkgs.restic} prune --retry-lock 2h";
          startAt = "04:00"; # later than every host's own daily/forget schedule
        };
      };

      # startAt above only sets OnCalendar; these add the same stable
      # per-host offset the backup timer uses (FixedRandomDelay: derived
      # from machine ID + unit name). restic-fleet-prune keeps its fixed
      # 04:00 - it runs on one host only, and --retry-lock covers it.
      timers = {
        restic-forget-daily.timerConfig = {
          FixedRandomDelay = true;
          RandomizedDelaySec = "3h";
        };
        restic-forget-pre-reinstall-backstop.timerConfig = {
          FixedRandomDelay = true;
          RandomizedDelaySec = "3h";
        };
      };
    };
  };
}
