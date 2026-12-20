# tcan-left: one of two "trashcan" Mac Pros (the cylindrical 2013 design)
# in the same rack mount - this is the left one.
{
  addresses,
  config,
  lib,
  pkgs,
  username,
  ...
}:
{
  imports = [
    ./disk-config.nix
    ./hardware-configuration.nix
    ./monitoring.nix
    ../../../shared/nixos/log-shipping.nix
  ];

  system.stateVersion = "26.05";

  boot = {
    # Real UEFI hardware (confirmed via /sys/firmware/efi on the live
    # installer), not a cloud VM - systemd-boot over GRUB, no need for
    # GRUB's efiInstallAsRemovable workaround that hetznix01's KVM-based
    # host needs.
    loader = {
      efi.canTouchEfiVariables = true;
      systemd-boot.enable = true;
    };

    # bcachefs is out-of-tree again (kernel maintainer conflict, back to a
    # DKMS-style module) - the installer ISO carries this same wiring
    # (pkgs/bcachefs-installer-iso) for format-time support, but that
    # doesn't carry over to the installed system on its own. Without this,
    # a future kernel update could leave this host unable to mount its own
    # bcachefs root on reboot.
    #
    # kernelPackages deliberately tracks linuxPackages_latest (mainline)
    # rather than the channel's default LTS kernel - a standing policy for
    # bcachefs hosts, same as star1, not a temporary pin. bcachefs-tools'
    # out-of-tree module is developed against current mainline, and the
    # LTS line is where it breaks: 6.18's point releases picked up VFS
    # inode-state accessor changes in linux/fs.h that broke the DKMS module
    # (NixOS/nixpkgs issue 591440, since closed). Mainline also gets
    # bcachefs-relevant fixes first. The trade-off is that major kernel
    # versions arrive with channel bumps, so check the module still builds
    # (CI does) whenever linuxPackages_latest moves. Stays on the main
    # nixpkgs input - this superseded an earlier commit that pinned a whole
    # separate, frozen nixpkgs revision for the kernel instead.
    extraModulePackages = [ config.boot.kernelPackages.bcachefs ];
    kernelPackages = pkgs.linuxPackages_latest;
    supportedFilesystems = [ "bcachefs" ];
  };

  networking = {
    # No social-reader-mcp hosts entry here on the bare host - only
    # Danny's own container (hermes/danny/social-digest.nix) actually
    # talks to the MCP, so that's the only place that needs it.
    # privateNetwork=false shares the network namespace, not /etc/hosts,
    # which is per-container (hermes-agent-fleet-plan issue 37/40).
    #
    # monitoring.* does need one here though: this host's own vector
    # agent (log-shipping.nix) ships over the bare host's network, not a
    # container's, and the public hostname's hairpin NAT path back
    # through the UniFi doesn't work reliably for on-prem callers - same
    # reasoning as nixnuc/id.home.technicalissues.us.
    extraHosts = ''
      ${addresses.byName.pigate} monitoring.home.technicalissues.us
    '';

    firewall = {
      allowedTCPPorts = lib.pipe config.genebean.ports [
        builtins.attrValues
        (builtins.filter (e: e.openFirewall && e.protocol == "tcp"))
        (map (e: e.port))
      ];
      allowedUDPPorts = lib.pipe config.genebean.ports [
        builtins.attrValues
        (builtins.filter (e: e.openFirewall && e.protocol == "udp"))
        (map (e: e.port))
      ];
    };

    hostId = "f1fae95a"; # head -c4 /dev/urandom | od -A none -t x4

    useDHCP = false;
    networkmanager.enable = false;
    useNetworkd = true;
    # Only active NIC at install time (confirmed via `ip -brief link` on
    # the live installer) - enp12s0 exists (dual-NIC Mac Pro) but was
    # DOWN/unconnected.
    interfaces.enp11s0.useDHCP = true;
  };

  programs.mtr.enable = true;

  services = {
    fail2ban.enable = true;
    logrotate.enable = true;
    resolved.enable = true;
  };

  sops.defaultSopsFile = ./secrets.yaml;

  # No swap partition (disk-config.nix) - bcachefs' native swapfile
  # support is still maturing, zram is simpler and this host has plenty
  # of RAM to make it effective.
  zramSwap.enable = true;

  users.users.${username} = {
    isNormalUser = true;
    description = "Gene Liverman";
    extraGroups = [ "wheel" ];
    linger = true;
  };
}
