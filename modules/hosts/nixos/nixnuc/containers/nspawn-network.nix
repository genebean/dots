# nixnuc's side of VLAN 2332, the "services" zone pigate (the DMZ
# reverse-proxy host) reaches this host's backend apps on, and of the
# NixOS (systemd-nspawn) containers that live on it. It replaces an
# earlier, abandoned vlan23 attempt that used this same 192.168.23.x
# address space for something else.
#
# vlan2332 (tagged on eno1, nixnuc's only Ethernet port) is the sole
# member of the br-apps bridge. Containers attach to the bridge with
# hostBridge and get their own static address on the VLAN
# (nspawn-addresses.nix), with the UDM SE as gateway and DNS - the same
# model as star1's br-observe (star1/default.nix). nixnuc's own address,
# 192.168.23.130, sits on the bridge rather than on vlan2332: an
# interface that's a bridge port can't hold an address of its own.
#
# Temporary state, until nixnuc's last service moves into a container:
# the containers and nixnuc's own services (on .130) share L2 here, so
# traffic between them skips the UDM's firewall. Each container's own
# firewall opens only its own ports, and two filters on the bridge
# (`portFilter` below) close the rest of the gap:
#
# 1. No container can reach nixnuc itself. Anything a container sends
#    that the bridge would hand to the host is dropped, except ARP.
#    It's keyed on the bridge port the frame comes in on (every
#    container's host-side veth is vb-<name>), not on addresses, so it
#    holds even against a container that gets past filter 2, and it
#    covers every later container without a change here. The
#    containers need nothing from the host: they reach each other
#    (the kiosk -> Immich) across the bridge and everything else
#    through the UDM, and nixos-container / machinectl manage them
#    through the host's kernel, not the network. It also means nixnuc
#    can't open connections to them (the replies are dropped), which
#    nothing needs.
# 2. No container can pretend to be anything else on the VLAN. Each
#    vb-<name> port accepts only IPv4 and ARP sent from that
#    container's own MAC and IP (nspawn-addresses.nix); a different
#    source (the UDM's .129, nixnuc's .130, pigate, another container),
#    any other protocol (IPv6, VLAN-tagged frames) and any vb-* port
#    not listed there are dropped.
#
# The gap closes when .130 is removed and the bridge carries containers
# only; Beads epic agents-beads-collaboration-pvb tracks that. Filter 1
# stays useful after that (nixnuc keeps no business being reachable from
# its containers), and filter 2 is the pattern for every later
# container.
#
# Both live in an nftables table of the bridge family, the layer that
# sees each frame's bridge port. nixnuc's own firewall (and Docker's)
# is iptables, here the nf_tables backend; this table sits beside it and
# loads from its own unit, nspawn-port-filter.service, which every
# container on the bridge requires, so a container doesn't start
# without it.
{ lib, pkgs, ... }:
let
  addrs = import ./nspawn-addresses.nix;
  containerNames = lib.attrNames addrs.addresses;
  # The host-side end of a container's veth on the bridge, as
  # nixos-containers names it (systemd-nspawn --network-bridge).
  vethName = name: "vb-${name}";
  nft = "${pkgs.nftables}/bin/nft";

  # Filter 2, one container's port: only its own MAC, and its own IP in
  # both IPv4 and ARP.
  containerRules =
    name:
    let
      ip = addrs.addresses.${name};
      mac = addrs.macAddresses.${name};
      port = vethName name;
    in
    ''
      iifname "${port}" ether saddr ${mac} arp saddr ether ${mac} arp saddr ip ${ip} accept
      iifname "${port}" ether saddr ${mac} ip saddr ${ip} accept
    '';

  # The first two lines make the load replace the table atomically
  # whether or not it already exists.
  portFilter = pkgs.writeText "nspawn-port-filter.nft" ''
    table bridge nspawn_ports
    delete table bridge nspawn_ports
    table bridge nspawn_ports {
      # Filter 2: every frame entering the bridge from a container,
      # whether it's going to another container, out to the VLAN or to
      # the host.
      chain prerouting {
        type filter hook prerouting priority filter; policy accept;
        ${lib.concatMapStrings containerRules containerNames}
        iifname "vb-*" drop
      }
      # Filter 1: frames from a container that the bridge hands to the
      # host itself.
      chain input {
        type filter hook input priority filter; policy accept;
        iifname "vb-*" ether type arp accept
        iifname "vb-*" drop
      }
    }
  '';
in
{
  assertions = [
    # Container addresses are placeholders until the owner picks them -
    # see nspawn-addresses.nix.
    {
      assertion = !lib.any (lib.hasPrefix "192.0.2.") (lib.attrValues addrs.addresses);
      message = "nixnuc: nspawn-addresses.nix still has TODO placeholder container addresses.";
    }
    {
      assertion = lib.attrNames addrs.macAddresses == containerNames;
      message = "nixnuc: nspawn-addresses.nix needs a macAddresses entry for exactly each container in addresses.";
    }
    # Longer names would be shortened by systemd-nspawn, and filter 2
    # would then drop everything from that container.
    {
      assertion = lib.all (name: lib.stringLength (vethName name) <= 15) containerNames;
      message = "nixnuc: a container name in nspawn-addresses.nix is over 12 characters (its vb-<name> veth must fit IFNAMSIZ).";
    }
  ];

  # `nft list table bridge nspawn_ports` to inspect the filters (the
  # iptables-nft tools don't show bridge-family tables).
  environment.systemPackages = [ pkgs.nftables ];

  networking = {
    bridges.${addrs.bridge}.interfaces = [ "vlan2332" ];
    # networking.bridges only generates a .network file for each member
    # interface, not for the bridge itself; this entry is what makes
    # networkd manage and bring up the bridge (on star1, whose bridge has
    # no address, it's a bare useDHCP = false for that reason alone).
    interfaces.${addrs.bridge}.ipv4 = {
      addresses = [
        {
          address = addrs.hostAddress;
          inherit (addrs) prefixLength;
        }
      ];
      # Explicit route for the wider 192.168.23.0/24 block via this
      # VLAN's gateway, not just pigate's own /30 - without it, replies
      # to pigate (or anything else later carved out of this same /24)
      # would go out this host's main LAN default route instead, an
      # asymmetric path the UniFi's stateful zone firewall would drop as
      # an unrecognized return packet.
      routes = [
        {
          address = "192.168.23.0";
          prefixLength = 24;
          via = addrs.gateway;
        }
      ];
    };
    vlans.vlan2332 = {
      id = 2332;
      interface = "eno1";
    };
  };

  # The fleet-wide lldpd (modules/hosts/nixos/default.nix) runs on every
  # interface it finds; restricted to the physical NIC so it doesn't
  # chatter on the bridge and the containers' veths, which have no switch
  # port to report to. -I can only be given once (comma-separate more
  # than one interface), as found on star1.
  services.lldpd.extraArgs = [
    "-I"
    "eno1"
  ];

  systemd = {
    # networkd defaults to IPv6AcceptRA=yes on the bridge and waits for a
    # Router Advertisement that never comes (VLAN 2332 has no IPv6; vlan2332
    # shows only a link-local address). On star1 that left the bridge
    # "configuring" forever, which made systemd-networkd-wait-online time
    # out and deploy-rs roll back. It matters here as soon as .130 leaves
    # and the bridge has no IPv4 address to settle on either.
    # "40-<bridge>" is the exact name networking.interfaces generates, so
    # this merges into that file; a bare "<bridge>" key would make a second
    # file networkd never picks. Found and explained on star1
    # (star1/default.nix).
    network.networks."40-${addrs.bridge}".networkConfig.IPv6AcceptRA = false;

    services.nspawn-port-filter = {
      before = map (name: "container@${name}.service") containerNames;
      description = "Bridge filters for nixnuc's nspawn containers";
      # A rule change reloads the table in place instead of restarting
      # this unit, which would restart every container that requires it.
      reloadIfChanged = true;
      # Required, not just wanted: a container never runs unfiltered, and
      # stopping this stops them.
      requiredBy = map (name: "container@${name}.service") containerNames;
      serviceConfig = {
        ExecReload = "${nft} -f ${portFilter}";
        ExecStart = "${nft} -f ${portFilter}";
        ExecStop = "-${nft} delete table bridge nspawn_ports";
        RemainAfterExit = true;
        Type = "oneshot";
      };
      wantedBy = [ "multi-user.target" ];
    };
  };
}
