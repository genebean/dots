# disko only creates a bcachefs subvolume at initial `disko format` time -
# a plain NixOS activation/boot never does, confirmed the hard way
# (2026-11-29): adding a new subvolumes.<name> entry to disk-config.nix and
# deploying normally left the mount unit failing with "Mount process
# finished, but there is no mount" / result 'protocol', because the
# subvolume genuinely didn't exist on disk yet. Same gap zfs-datasets.nix
# closes for nixnuc's ZFS datasets - this is the bcachefs equivalent.
#
# grafana's subvolume was created and verified by hand first, to nail
# down the correct bcachefs subvolume/mount semantics before trusting an
# automated script with it (its disk-config.nix entry is
# "subvolumes/storage/grafana" - see that file's comment for why it's
# nested under "subvolumes/storage" rather than a true top-level sibling:
# a true sibling needs a bare, unmounted-filesystem mount, which collides
# (EBUSY) with /storage and /storage/victorialogs already being live-
# mounted; nesting under an already-mounted parent subvolume works with
# zero downtime instead). postgres and victoriametrics are nested the
# same way, so they're listed here too - idempotent, so no cost to
# covering them even though they already exist.
#
# victorialogs was originally a true top-level sibling too (retrofitted
# in after initial provisioning, not as cleanly as the subvolumes above)
# - migrated in place 2026-11-29 (stop container, rsync data out,
# unmount+recreate the subvolume nested under "subvolumes/storage",
# rsync data back in) specifically so it could join this same idempotent
# list instead of needing its own special-cased creation path. /storage
# itself (the root everything above nests under) is now the only
# subvolume on this host not made this way - structurally unavoidable,
# it can't nest under itself.
#
# To add a new one: add its name to subvolumeNames below - that's the
# only place it needs to go.
{ pkgs, ... }:
let
  subvolumeNames = [
    "grafana"
    "postgres"
    "tempo"
    "victorialogs"
    "victoriametrics"
  ];
in
{
  systemd.services.bcachefs-create-storage-subvolumes = {
    after = [ "storage.mount" ];
    before = (map (name: "storage-${name}.mount") subvolumeNames) ++ [
      # Explicit because DefaultDependencies is off (see unitConfig below)
      "shutdown.target"
    ];
    conflicts = [ "shutdown.target" ];
    description = "Create missing bcachefs subvolumes under /storage";
    script =
      let
        bcachefs = "${pkgs.bcachefs-tools}/bin/bcachefs";
      in
      builtins.concatStringsSep "\n" (
        map (
          name:
          "${bcachefs} subvolume list /storage | grep -qw ${name} || ${bcachefs} subvolume create /storage/${name}"
        ) subvolumeNames
      );
    serviceConfig.Type = "oneshot";
    # Same reasoning as zfs-datasets.nix's identical override: the mount
    # units above belong to local-fs.target, which sysinit.target waits
    # for - a normal service is implicitly After=sysinit.target, closing
    # the loop. switch-to-configuration can't break that cycle the way
    # boot can, so any deploy that restarts sysinit-reactivation.target
    # would fail with "Transaction order is cyclic" without this.
    unitConfig.DefaultDependencies = false;
    wantedBy = [ "multi-user.target" ];
  };
}
