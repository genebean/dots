# VLAN 2332 on nixnuc: the "services" zone pigate (the DMZ reverse-proxy
# host) reaches this host's backend apps on, and the NixOS
# (systemd-nspawn) containers that live on it.
#
# vlan2332 (tagged on eno1, nixnuc's only Ethernet port) is the sole
# member of the br-apps bridge. Each container attaches to the bridge
# with its own static address on the VLAN and the UDM SE as gateway and
# DNS - the same model as star1's br-observe (star1/default.nix).
#
# nixnuc's own address, 192.168.23.130 (nixnuc-services), sits on the
# bridge too, because a bridge port can't hold an address. That's
# temporary, until nixnuc's last service moves into a container (Beads
# epic agents-beads-collaboration-pvb). Until then the containers and
# nixnuc's own services share L2, so traffic between them skips the UDM's
# firewall. Each container's own firewall opens only its own ports, and
# two filters (`portFilter` below) close the rest of the gap:
#
# 1. No container can reach nixnuc itself.
# 2. No container can pretend to be anything else on the VLAN.
#
# Both stay useful once .130 is gone.
{
  addresses,
  config,
  lib,
  pkgs,
  ...
}:
let
  # At most 15 characters (IFNAMSIZ): a longer name passes evaluation but
  # the bridge silently fails to create - star1's first try,
  # br-observability, did.
  bridge = "br-apps";

  # Every container on the bridge, with its eth0's MAC: locally
  # administered (02:...), so it can't clash with a real NIC's; 6e:6e is
  # "nn" in ASCII. The filters match on it, so a wrong one fails
  # closed: the container gets no network. To add a container:
  #
  # - name it nn-<service> (nn is short for nixnuc), at most 12
  #   characters. systemd-nspawn calls the host's end of its link
  #   vb-<name>, and an interface name holds 15; past that it swaps the
  #   end for a hash, and the filters below wouldn't match.
  # - give that name an address in the services subnet of
  #   modules/genebean/data/addresses.nix (static only, no DHCP)
  # - add it here, with the next MAC
  # - describe what it runs in its own file, as immich.nix does. The
  #   shared wiring (`containers` below) is already done for it.
  macAddresses = {
    nn-im-kiosk = "02:6e:6e:00:00:02";
    nn-immich = "02:6e:6e:00:00:01";
  };
  containerNames = lib.attrNames macAddresses;
  containerUnits = map (name: "container@${name}.service") containerNames;

  # VLAN 2332 in the fleet address map: gateway, DNS, prefix length and
  # the addresses on it.
  services = addresses.subnets.services;
  addressOf = name: addresses.byName.${name};

  nft = "${pkgs.nftables}/bin/nft";
  # Every container address, as an nftables set: { a, b, ... }.
  containerAddrSet = "{ ${lib.concatMapStringsSep ", " addressOf containerNames} }";

  # Filter 2, one container's port: only its own MAC, and its own IP in
  # both IPv4 and ARP.
  containerRules =
    name:
    let
      ip = addressOf name;
      mac = macAddresses.${name};
      veth = "vb-${name}";
    in
    ''
      iifname "${veth}" ether saddr ${mac} arp saddr ether ${mac} arp saddr ip ${ip} accept
      iifname "${veth}" ether saddr ${mac} ip saddr ${ip} accept
    '';

  # Filter 1 is in two parts:
  #
  # - The bridge table's input chain drops whatever the bridge would hand
  #   from a container to the host, except ARP. It matches on the port
  #   (every container's veth starts vb-), not on addresses, so it holds
  #   even against a container that gets past filter 2. The containers
  #   need nothing from the host: they reach each other across the bridge
  #   and everything else through the UDM, and nixos-container /
  #   machinectl don't use the network. It also means nixnuc can't open
  #   connections to them (the replies are dropped), which nothing needs.
  # - That isn't enough alone: a container can send a packet for one of
  #   nixnuc's addresses to the UDM's MAC instead, and the UDM routes it
  #   back in through vlan2332 or eno1, not a vb-* port. So the inet table
  #   drops anything from a container's address to a local one, on every
  #   interface. Filter 2 is what makes that source address trustworthy.
  #
  # Filter 2 drops everything that isn't a container's own MAC and address
  # on its own port: any other source, any other protocol (IPv6,
  # VLAN-tagged frames), and any vb-* port not in `macAddresses`.
  #
  # nixnuc's own firewall and Docker's are iptables (nf_tables backend).
  # These tables sit beside them - a drop in any of them is final - and
  # load from their own unit, nspawn-port-filter.service.
  #
  # The first two lines of each table make the load replace it
  # atomically whether or not it already exists.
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

    table inet nspawn_host
    delete table inet nspawn_host
    table inet nspawn_host {
      # Filter 1, by source: packets from a container that reach the host
      # any other way, e.g. routed back by the UDM.
      #
      # prerouting at raw priority runs before Docker's DNAT (dstnat), so
      # `fib daddr type local` still sees the address the container aimed
      # at (.130, 192.168.20.190, ...), not the Docker container it would
      # be rewritten to. With br_netfilter loaded, container traffic
      # bridged past the host passes this hook too; its destination (the
      # other container, the UDM, pigate, the internet) isn't local, so
      # it keeps flowing.
      chain prerouting {
        type filter hook prerouting priority raw; policy accept;
        ip saddr ${containerAddrSet} fib daddr type local drop
      }
      # Backstop for anything delivered to the host some other way.
      chain input {
        type filter hook input priority filter; policy accept;
        ip saddr ${containerAddrSet} drop
      }
    }
  '';
in
{
  assertions = [
    {
      assertion = lib.all (name: lib.any (host: host.name == name) services.hosts) containerNames;
      message = "nixnuc: every container in nspawn-network.nix's macAddresses needs an address in the services subnet (VLAN 2332) of modules/genebean/data/addresses.nix.";
    }
    {
      assertion = lib.all (name: lib.stringLength name <= 12) containerNames;
      message = "nixnuc: container names in nspawn-network.nix can be at most 12 characters (see macAddresses there).";
    }
  ];

  # The wiring every container on the bridge shares. Each one's own file
  # adds what it runs, its bind mounts and its firewall ports; the module
  # system merges the two `config`s.
  containers = lib.genAttrs containerNames (name: {
    autoStart = true;
    config = {
      imports = [ ./nspawn-common.nix ];

      networking.interfaces.eth0 = {
        ipv4.addresses = [
          {
            address = addressOf name;
            inherit (services) prefixLength;
          }
        ];
        macAddress = macAddresses.${name};
      };
      # Reuse the host's package set. By default each container would
      # import nixpkgs again, which makes every evaluation of this host
      # slower and larger. nixpkgs.config set inside a container is
      # rejected with this on; set it on the host instead.
      nixpkgs = { inherit pkgs; };
      # The host's, so logs, scheduled jobs and backup names agree.
      time = { inherit (config.time) timeZone; };
    };
    hostBridge = bridge;
    privateNetwork = true;
    # A container is its own module tree and doesn't see the host's module
    # args; this hands it `addresses`.
    specialArgs = { inherit addresses; };
  });

  # `nft list table bridge nspawn_ports` and `nft list table inet
  # nspawn_host` to inspect the filters (the iptables-nft tools don't
  # show bridge-family tables).
  environment.systemPackages = [ pkgs.nftables ];

  networking = {
    bridges.${bridge}.interfaces = [ "vlan2332" ];
    # networking.bridges only generates a .network file for each member
    # interface, not for the bridge itself; this entry is what makes
    # networkd manage and bring up the bridge (on star1, whose bridge has
    # no address, it's a bare useDHCP = false for that reason alone).
    interfaces.${bridge}.ipv4 = {
      addresses = [
        {
          # Temporary, see the top of this file.
          address = addresses.byName.nixnuc-services;
          inherit (services) prefixLength;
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
          via = services.gateway;
        }
      ];
    };
    vlans.vlan2332 = {
      id = services.vlan;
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
    network.networks."40-${bridge}".networkConfig.IPv6AcceptRA = false;

    services.nspawn-port-filter = {
      before = containerUnits;
      description = "Bridge filters for nixnuc's nspawn containers";
      # A rule change reloads the tables in place instead of restarting
      # this unit, which would restart every container that requires it.
      reloadIfChanged = true;
      # Required, not just wanted: a container never runs unfiltered, and
      # stopping this stops them.
      requiredBy = containerUnits;
      serviceConfig = {
        ExecReload = "${nft} -f ${portFilter}";
        ExecStart = "${nft} -f ${portFilter}";
        ExecStop = [
          "-${nft} delete table bridge nspawn_ports"
          "-${nft} delete table inet nspawn_host"
        ];
        RemainAfterExit = true;
        Type = "oneshot";
      };
      wantedBy = [ "multi-user.target" ];
    };
  };
}
