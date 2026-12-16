{
  config,
  hostname,
  lib,
  pkgs,
  username,
  ...
}:
{
  imports = [
    ../../shared/nixos/internationalisation.nix
  ];

  environment = {
    shells = with pkgs; [
      bash
      zsh
    ];
    systemPackages =
      with pkgs;
      [
        age
        file
        ghostty.terminfo
        iftop
        inetutils
        iotop
        lsof
        mosquitto
        net-tools
        smartmontools
        sops
        ssh-to-age
        sysstat
        tailscale
        unzip
        wget
        xidel
      ]
      # Development tooling, gated by the same home-manager option as the
      # user-level tooling (modules/genebean/home/dev-tools.nix) - off on
      # the kiosks.
      ++ lib.optionals config.home-manager.users.${username}.genebean.devTools.enable [
        claude-code
        dconf2nix
        python3
        rclone
      ];
  };

  fonts.fontDir.enable = true;
  fonts.packages = with pkgs; [
    font-awesome
    nerd-fonts.hack
    # Pulled from https://github.com/NixOS/nixpkgs/blob/nixos-25.05/pkgs/data/fonts/nerd-fonts/manifests/fonts.json
    nerd-fonts.sauce-code-pro
  ];

  networking.hostName = "${hostname}";

  nix.settings = {
    accept-flake-config = true;
    allowed-users = [ "${username}" ];
    download-buffer-size = 524288000;
    experimental-features = [
      "flakes"
      "nix-command"
    ];
    # Auth for the self-hosted Attic cache (genebean/dots#677) - the
    # substituter URL/key live in modules/genebean/data/nix-caches.nix
    # like every other cache. System-level, not home-manager's own
    # nix.settings, since home-manager's sops module isn't imported for
    # NixOS hosts (only Darwin/the standalone host have that).
    netrc-file = config.sops.secrets."attic-netrc".path;
    trusted-users = [ "${username}" ];
  };

  sops.secrets."attic-netrc".sopsFile = ../../shared/secrets.yaml;

  programs = {
    bandwhich.enable = true;
    zsh.enable = true;
  };

  security.sudo.wheelNeedsPassword = false;

  services = {
    # Fleet-wide so every host shows up correctly in the UniFi controller's
    # topology map - without it, a connected host is just an unlabeled
    # client as far as the switch/controller can tell. Hosts with bridges
    # or container veths (currently just star1) restrict which interfaces
    # it actually runs on via extraArgs - see that host's own override.
    lldpd.enable = true;
    openssh.enable = true;
  };

  sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

  # dbus-broker's unit is Type=notify-reload, but it doesn't send the
  # RELOADING=1/READY=1 handshake systemd expects for that type - every
  # `nixos-rebuild switch`/deploy that touches its config hangs for the
  # full TimeoutStartSec (90s) then fails the whole activation. This is
  # an upstream systemd/dbus-broker bug (systemd/systemd#37515), not
  # anything host-specific - confirmed reproduced on nixnuc, but every
  # host is equally exposed once something changes dbus-broker's
  # config.
  #
  # Restarting instead of reloading isn't safe either - also confirmed
  # on nixnuc: switch-to-configuration's own remaining steps (starting
  # other changed units) talk to systemd over D-Bus, so stopping
  # dbus-broker mid-switch stranded the activation script with "Failed
  # to process dbus messages... disconnected from D-Bus?" and left the
  # bus down until a manual `systemctl start dbus.socket` - a real
  # outage on a host running "most services" (see AGENTS.md). Since
  # this is such a foundational service, the safe answer is to leave it
  # untouched by every switch entirely (neither reload nor restart) and
  # let it only actually pick up a new dbus-broker on the next real
  # reboot, same as how systemd itself is typically treated.
  systemd.services.dbus-broker = {
    reloadIfChanged = lib.mkForce false;
    restartIfChanged = lib.mkForce false;
  };

  # Same bug, same fix, but for the per-user session bus - confirmed
  # separately on nixnuc: its user-session dbus-broker (distinct systemd
  # instance from the system one above) hit the identical reload hang
  # during a deploy, which cascaded into the whole activation failing and
  # even the automatic rollback tripping over the same hang on its way
  # back to the previous generation. NixOS's systemd.user.services.* mirrors
  # systemd.services.* for the user instance, so the same override applies.
  systemd.user.services.dbus-broker = {
    reloadIfChanged = lib.mkForce false;
    restartIfChanged = lib.mkForce false;
  };

  time.timeZone = "America/New_York";

  users.defaultUserShell = pkgs.zsh;
}
