{
  determinateNixVersion,
  pkgs,
  username,
  ...
}:
{
  environment.etc = {
    "nix/nix.custom.conf".text = ''
      trusted-users = root ${username}
      accept-flake-config = true
      # 500 MiB, same as the NixOS and darwin hosts' nix.settings - the
      # 64 MiB default fills during large substitutions ("download buffer
      # is full"). Daemon-side, so it belongs here, not in home-manager's
      # per-user nix.conf.
      download-buffer-size = 524288000

      # Add an include line here for each genebean system-manager module that
      # writes a file under /etc/nix/nix.conf.d/ so Determinate Nix picks it up.
      include /etc/nix/nix.conf.d/genebean-caches.conf
    '';

    # system-manager has no security.sudo-style option of its own (confirmed
    # against its module tree - nix/modules/ only has auto-upgrade, environment,
    # etc, systemd, tmpfiles; no sudo/security module at all), so this goes
    # through the same raw-file escape hatch as nix.custom.conf above. Needed
    # for `system-manager switch --sudo` to run non-interactively - without
    # it, every switch stops for a password prompt. Scoped to the one command
    # it actually runs (confirmed by reading system-manager's own source,
    # crates/system-manager/src/main.rs): `invoke_engine_local` always shells
    # out to `sudo <store-path>/bin/system-manager-engine <args>` - the binary
    # name (ENGINE_BIN = "system-manager-engine") is a fixed constant, only
    # the store-path hash prefix changes per generation, same reasoning as
    # mightymac's existing `/nix/store/*/activate-rs *` deploy-rs rule
    # (modules/hosts/darwin/mightymac/default.nix). mode = "0440" (copy, not
    # the default symlink) - sudo's own strictness about included files, and
    # it's literally this module's own documented example value for exactly
    # this kind of file. No dot in the filename - Debian/Ubuntu's sudoers.d
    # #includedir skips any entry whose name contains one.
    "sudoers.d/system-manager" = {
      mode = "0440";
      text = ''
        ${username} ALL=(root) NOPASSWD: /nix/store/*/bin/system-manager-engine *
      '';
    };
  };

  # Keeps the host's Determinate Nix (daemon and the default profile's nix)
  # at the version of the determinate-nix flake input, which also supplies
  # system-manager's own nix (packages.system-manager in flake.nix) - bump
  # the input's tag (Renovate does) and nixup moves both together. Nothing
  # else updates Determinate Nix here: determinate-nixd has no auto-upgrade
  # setting. It pins in both directions - a newer version installed by hand
  # is moved back to the pinned one on the next run of this unit.
  #
  # Runs at boot (system-manager.target) and on every activation where the
  # unit changed: the version is baked into the script, so a new pin is a
  # new unit, and system-manager restarts changed units
  # (crates/system-manager-engine/src/activate/services.rs) - a plain
  # `start` would be a no-op on an already-active oneshot. Needs
  # network access to install.determinate.systems when it does upgrade, and
  # the host must be logged in to FlakeHub once (`determinate-nixd login`):
  # determinate-nixd refuses to upgrade otherwise. If either is missing,
  # the unit fails and nixup reports it. See README.md's "Determinate Nix
  # on home-manager-only hosts".
  systemd.services.determinate-nix-version = {
    after = [ "nix-daemon.service" ];
    description = "Pin Determinate Nix to ${determinateNixVersion}";
    serviceConfig = {
      ExecStart = pkgs.writeShellScript "determinate-nix-version" ''
        set -euo pipefail
        wanted="${determinateNixVersion}"
        # `determinate-nixd version` exits 1 when a newer release exists,
        # so its status is ignored and only its output is parsed, e.g.
        # "Determinate Nixd daemon version: 3.8.2".
        current="$(/usr/local/bin/determinate-nixd version 2>&1 || true)"
        current="$(printf '%s\n' "$current" | ${pkgs.gnused}/bin/sed -n 's/^Determinate Nixd daemon version: //p')"
        if [ "$current" = "$wanted" ]; then
          echo "Determinate Nix is already at $wanted"
          exit 0
        fi
        echo "Moving Determinate Nix from ''${current:-unknown} to $wanted"
        # The "v" prefix matches Determinate's documented example
        # (`determinate-nixd upgrade --version v3.6.2`).
        exec /usr/local/bin/determinate-nixd upgrade --version "v$wanted"
      '';
      RemainAfterExit = true;
      Type = "oneshot";
    };
    wantedBy = [ "system-manager.target" ];
  };
}
