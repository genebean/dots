{ username, ... }:
{
  environment.etc = {
    # system-manager has no security.sudo-style option of its own (confirmed
    # against its module tree - nix/modules/ only has auto-upgrade, environment,
    # etc, systemd, tmpfiles; no sudo/security module at all), so this goes
    # through a raw environment.etc file. Needed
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

  # These hosts run upstream Nix from the official Nix installer
  # (NixOS/nix-installer; see README.md, "Nix on home-manager-only
  # hosts"), whose /etc/nix/nix.conf this takes over: system-manager's nix
  # module (NixOS' config/nix.nix underneath) renders the whole file from
  # nix.settings,
  # like on the NixOS hosts, and backs up the installer's copy, restoring it
  # if system-manager is ever deactivated. It sets cache.nixos.org, its key,
  # trusted-users = root and max-jobs = auto itself; the extra caches come
  # from modules/genebean/system-manager/nix-caches.nix. The daemon is not
  # managed here: the installer's nix-daemon unit runs the Nix in root's
  # default profile. nix.package (nixpkgs' Nix, the default) is only what
  # system-manager checks this file with and adds to its own system path.
  nix = {
    enable = true;
    settings = {
      accept-flake-config = true;
      # The installer's build users (nixbld1..nixbld32, group nixbld).
      # NixOS sets this in nix-daemon.nix, which system-manager does not
      # import; without it Nix would build as root.
      build-users-group = "nixbld";
      # 500 MiB, same as the NixOS and darwin hosts - the 64 MiB default
      # fills during large substitutions ("download buffer is full").
      download-buffer-size = 524288000;
      # root comes from the nix module itself.
      trusted-users = [ username ];
    };
  };
}
