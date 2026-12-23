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
    ./bcachefs-subvolumes.nix
    ./containers/grafana.nix
    ./containers/postgres.nix
    ./containers/syslog-vector.nix
    ./containers/tempo.nix
    ./containers/victorialogs.nix
    ./containers/victoriametrics.nix
    ./disk-config.nix
    ./hardware-configuration.nix
    ./monitoring.nix
    ../../../shared/nixos/log-shipping.nix
  ];

  system.stateVersion = "26.05";

  boot = {
    # bcachefs is out-of-tree again (kernel maintainer conflict, back to a
    # DKMS-style module) - the installer ISO carries this same wiring
    # (pkgs/bcachefs-installer-iso) for format-time support, but that
    # doesn't carry over to the installed system on its own. Without this,
    # a future kernel update could leave this host unable to mount its own
    # bcachefs root on reboot.
    #
    # kernelPackages (below) deliberately tracks linuxPackages_latest
    # (mainline) rather than the channel's default LTS kernel - a standing
    # policy for bcachefs hosts, same as tcan-left, not a temporary pin.
    # bcachefs-tools' out-of-tree module is developed against current
    # mainline, and the LTS line is where it breaks: 6.18's point releases
    # picked up VFS inode-state accessor changes in linux/fs.h that broke
    # the DKMS module (NixOS/nixpkgs issue 591440, since closed). Mainline
    # also gets bcachefs-relevant fixes first. The trade-off is that major
    # kernel versions arrive with channel bumps, so check the module still
    # builds (CI does) whenever linuxPackages_latest moves.
    #
    # This also removes the earlier zfs/bcachefs conflict this host had
    # (zfs and the bcachefs DKMS module want different kernel lines, and
    # only one filesystem driver is needed now that storage/disk-config.nix
    # moved the "storage" pool off zfs and onto a second bcachefs
    # filesystem) - supportedFilesystems no longer needs "zfs" at all.
    extraModulePackages = [ config.boot.kernelPackages.bcachefs ];
    kernelPackages = pkgs.linuxPackages_latest;
    # Real UEFI hardware (confirmed via /sys/firmware/efi on the live
    # installer), not a cloud VM - systemd-boot over GRUB.
    loader = {
      efi.canTouchEfiVariables = true;
      systemd-boot.enable = true;
    };
    supportedFilesystems = [ "bcachefs" ];
  };

  environment.systemPackages = with pkgs; [
    bcachefs-tools
  ];

  # VLAN 2331 ("observability" in UniFi) - 192.168.23.96/27, UDM SE at .97.
  # Carries the containers backing star1's observability/AI-gateway stack
  # (VictoriaLogs, VictoriaMetrics, Grafana, and Tempo landed; LiteLLM and
  # MLflow - Tempo's intended primary trace source - to follow).
  # Kept separate from nixnuc's existing services VLAN on purpose: same
  # "only pigate may reach this" reachability model, but a different trust
  # domain on a different physical host - sharing one VLAN would let
  # same-VLAN traffic between the two hosts skip the UDM's inter-VLAN
  # firewall entirely (plain L2, no router hop), losing the second
  # enforcement layer behind each container's own nftables rules.
  #
  # Rides enp2s0's sibling 2.5G port (enp3s0) as the VLAN's untagged/access
  # port - the switch port it's plugged into is configured for VLAN 2331
  # untagged, so no 802.1Q tagging is needed on the host side at all
  # (no vlans.* config, unlike a trunked port). Keeps this VLAN's traffic
  # on its own physical NIC entirely, separate from enp2s0's own untagged
  # management traffic.
  #
  # No IP assigned to the bridge itself - nothing on star1's own host
  # network namespace needs to originate traffic on this VLAN today (star1
  # ships its own journal through pigate's /logsink like every other host,
  # not directly to the container). Only the containers attached via
  # hostBridge below get addresses here.
  networking = {
    bridges.br-observe.interfaces = [ "enp3s0" ];
    # This host's own vector agent (log-shipping.nix) ships over this
    # host's own network, not a container's - the public hostname's
    # hairpin NAT path back through the UniFi doesn't work reliably for
    # on-prem callers, same reasoning as nixnuc/id.home.technicalissues.us.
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

    hostId = "e88c847d"; # head -c4 /dev/urandom | od -A none -t x4

    interfaces = {
      # networking.bridges only generates a .network file for each member
      # interface (telling it to join the bridge) - not for the bridge
      # device itself, so without this it stays unmanaged by networkd and
      # never comes up, silently failing to forward anything between
      # enp3s0 and the containers attached via hostBridge. No address
      # needed - this just gets it managed and brought up.
      br-observe.useDHCP = false;
      # Only active NIC at install time (confirmed via `ip -brief link` on
      # the live installer) - wlan0 (RTL8852BE) exists but was DOWN/unused.
      enp2s0.useDHCP = true;
    };
    networkmanager.enable = false;
    useDHCP = false;
    useNetworkd = true;
  };

  programs.mtr.enable = true;

  services = {
    fail2ban.enable = true;
    fwupd.enable = true;
    # Fleet-wide default (modules/hosts/nixos/default.nix) runs on every
    # interface it finds - restricted here to the two real physical NICs
    # only. Without this it'd also chatter on br-observe and both
    # containers' veths, which have no switch port on the other end to
    # report to and would just add noise to the UniFi topology view.
    # -I can only be given once (confirmed live: a second -I fails with
    # "-I can only be used once" and crash-loops the unit) - one flag,
    # comma-separated pattern, not a repeated flag per interface.
    lldpd.extraArgs = [
      "-I"
      "enp2s0,enp3s0"
    ];
    logrotate.enable = true;
    resolved.enable = true;
    # autodetect (default true) covers the NVMe root disk too - modern
    # smartmontools detects NVMe under DEVICESCAN natively, same as nixnuc.
    smartd.enable = true;
  };

  sops.defaultSopsFile = ./secrets.yaml;

  # genebean.services.restic (home-gene.nix) only wires up the shared B2
  # repo's credentials/schedule - each host still has to declare its own
  # paths. This was missing entirely until now, which meant VictoriaLogs'
  # data wasn't actually being backed up despite restic being "enabled"
  # here. syslog-vector is deliberately not listed: its only state is a
  # disk-backed buffer (/var/lib/vector inside that container's own
  # rootfs, not bind-mounted to any /storage path) with no durable source
  # behind it to make backing it up meaningful.
  services.restic.backups.daily.paths = [
    "/storage/grafana"
    "/storage/postgres"
    "/storage/tempo"
    "/storage/victorialogs"
    "/storage/victoriametrics"
  ];

  # br-observe deliberately has no address (its own comment above explains
  # why), but systemd-networkd still defaults to IPv6AcceptRA=yes on it,
  # which starts an IPv6 Router Solicitation client and an RA-triggered
  # DHCPv6 client - confirmed live, 2026-11-29, via
  # `systemctl service-log-level systemd-networkd debug` +
  # `networkctl reconfigure br-observe`:
  #   link_check_ready(): dynamic addressing protocols are enabled but
  #   none of them finished yet.
  #   DHCPv6 client is configured.
  #   NDISC: Started IPv6 Router Solicitation client
  # Neither ever completes - there is zero IPv6 enabled on the UniFi
  # network backing this VLAN, so no Router Advertisement will ever
  # arrive - which leaves the interface stuck in "configuring" forever
  # and makes systemd-networkd-wait-online.service time out on every
  # activation that restarts it (deploy-rs treats that as fatal).
  # Disabling IPv6AcceptRA stops both protocols at once (RA-triggered
  # DHCPv6 is tied to AcceptRA processing, not the DHCP= setting above,
  # which is why DHCP=no alone didn't stop it) - the correct fix for an
  # interface that will never receive an RA by design, not a workaround.
  #
  # "40-br-observe" (not "br-observe") is the exact key
  # networking.interfaces.br-observe generates internally
  # (nixpkgs/nixos/modules/tasks/network-interfaces-systemd.nix's
  # `interfaceNetworks` uses "40-${i.name}") - this merges into that same
  # already-generated unit. A bare "br-observe" key (tried first) instead
  # produces a second, unprefixed file that never wins against "40-..."
  # under networkd's first-match-only file selection, so it had no effect
  # at all.
  systemd.network.networks."40-br-observe".networkConfig.IPv6AcceptRA = false;

  users.users.${username} = {
    description = "Gene Liverman";
    extraGroups = [ "wheel" ];
    isNormalUser = true;
    linger = true;
  };

  # No swap partition (disk-config.nix) - zramSwap instead, same reasoning
  # as tcan-left (bcachefs' native swapfile support is still maturing).
  zramSwap.enable = true;
}
