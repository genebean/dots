# The homelab's LAN IP allocations - the one place to look up which
# address belongs to what, and which ones are free. Everything here is
# RFC1918 space behind the UDM SE ("Leaky Cauldron"); nothing in it is
# reachable from the internet on its own.
#
# To see the whole map, sorted by IP and with each address's network:
#
#   nix eval --raw --file modules/genebean/data/addresses.nix table
#
# (A plain file eval - no flake, no host evaluation, so it's cheap.)
#
# Layout:
# - `subnets`: one entry per UniFi network this repo uses - CIDR, VLAN,
#   gateway, and the UDM's DHCP pool (`dhcp = { start; end; }`, or null
#   where the network is static only). Guest (VLAN 21, 192.168.21.0/24,
#   DHCP .100-.254) and Lab 241 (192.168.24.0/29) exist too but nothing
#   here touches them; add them if that changes.
# - `hosts`: every fixed address, keyed by IP, across all networks. Each
#   address's network is worked out from the CIDRs, not from where it
#   sits in the file.
#
# Conventions:
# - Key order, the exceptions to the repo's alphabetical rule: `subnets`
#   stays in network order (as below), `hosts` in IP order, each host
#   entry has `name` first, and each DHCP pool reads `start` then `end`.
#   Everything else is alphabetical.
# - KEEP `hosts` IN IP ORDER (numerically: .2 before .98 before .100),
#   grouped by network. Nothing in Nix depends on the order - attrset
#   keys are sorted as strings on evaluation, and `table` sorts
#   numerically on its own - but humans read this file top to bottom to
#   see what's taken, so insert each new entry where it belongs, not at
#   the end.
# - Only fixed addresses belong here: static ones and DHCP reservations.
#   Give a machine a reservation in UniFi before listing it.
# - A static address goes OUTSIDE its network's DHCP pool, or the UDM may
#   hand it to something else. An entry inside the pool must say
#   `dhcpReservation = true;` (set in UniFi too), or evaluation fails.
# - List devices Nix doesn't manage too (Home Assistant, ...): the point
#   is a full allocation map, not just the addresses some config reads.
# - `name` is unique across all networks, because it's the key of the
#   derived `byName` lookup. A host's own LAN address gets the bare
#   hostname; anything else on that host - an extra interface, an nspawn
#   container - gets `<hostname>-<what>` (`nixnuc-services`,
#   `star1-grafana`). nixnuc's containers use `nn-<what>` instead
#   (`nn-immich`; `nn` is short for `nixnuc`), to keep their interface
#   names short enough - see nixnuc's containers/nspawn-network.nix.
# - The gateway is the subnet's `gateway` field, not a `hosts` entry. On
#   every network the gateway (the UDM SE) is also the DNS server; the
#   derived `dns` attribute is the same address, for nameserver settings.
# - deploy-rs SSHes to a host's entry here (`byName.<hostname>`) when it
#   has one; see lib/mkDeployNode.nix.
#
# Using it: every lib/mk*.nix builder passes this file's value as the
# `addresses` module arg (NixOS, nix-darwin, system-manager and Home
# Manager modules alike), the same way `buzzChannels` is passed. Write
# `{ addresses, ... }:` and use
#   addresses.byName.pigate                 -> "192.168.23.2"
#   addresses.subnets.services.gateway      -> "192.168.23.129"
#   addresses.subnets.services.dns          -> "192.168.23.129"
#   addresses.subnets.services.prefixLength -> 25
# Don't import this file by relative path from a module; only code that
# isn't a module-system module (flake.nix's deploy-rs nodes) does that.
#
# Checks: a second entry for the same IP is already a Nix error
# ("attribute ... already defined"). On top of that, importing this file
# fails evaluation on a malformed IP (leading-zero octets included, so
# "010" can't sneak in as a second spelling of "10"), overlapping
# subnets, a duplicate name, an address (gateway included)
# that isn't inside exactly one subnet, a gateway that's also a host
# entry, a DHCP pool outside its subnet, or an entry inside a DHCP pool
# without `dhcpReservation = true` - so a bad edit fails every host's
# build in CI, not a deploy.
let
  subnets = {
    # UniFi "Default". The trusted main LAN.
    lan = {
      cidr = "192.168.20.0/24";
      dhcp = {
        start = "192.168.20.200";
        end = "192.168.20.254";
      };
      gateway = "192.168.20.1";
      vlan = 1;
    };
    # UniFi "IoT".
    iot = {
      cidr = "192.168.22.0/24";
      dhcp = {
        start = "192.168.22.100";
        end = "192.168.22.254";
      };
      gateway = "192.168.22.1";
      vlan = 22;
    };
    # UniFi "DMZ 231 - PiGate". A /30: room for the gateway and pigate.
    dmz = {
      cidr = "192.168.23.0/30";
      # A one-address pool holding pigate's reservation. pigate configures
      # the address statically too; the reservation is there so the
      # nixos-anywhere installer, which boots on DHCP, comes up on the
      # right IP.
      dhcp = {
        start = "192.168.23.2";
        end = "192.168.23.2";
      };
      gateway = "192.168.23.1";
      vlan = 231;
    };
    # UniFi "Observability Net". star1's nspawn containers, on the
    # br-observe bridge (modules/hosts/nixos/star1/default.nix).
    observe = {
      cidr = "192.168.23.96/27";
      dhcp = null; # static only
      gateway = "192.168.23.97";
      vlan = 2331;
    };
    # UniFi "Services 2332". The zone pigate reaches nixnuc's backend
    # apps on, and nixnuc's nspawn containers' network (br-apps).
    services = {
      cidr = "192.168.23.128/25";
      dhcp = null; # static only
      gateway = "192.168.23.129";
      vlan = 2332;
    };
  };

  # Keep in IP order - see the conventions above.
  hosts = {
    # -- lan: 192.168.20.0/24 --
    "192.168.20.190".name = "nixnuc";
    "192.168.20.191".name = "tcan-left";
    "192.168.20.193" = {
      name = "star1";
      dhcpReservation = true;
    };
    "192.168.20.201" = {
      name = "mightymac";
      dhcpReservation = true;
    };
    "192.168.20.205" = {
      name = "bigboy";
      dhcpReservation = true;
    };

    # -- iot: 192.168.22.0/24 --
    "192.168.22.22" = {
      name = "home-assistant";
      note = "not Nix-managed; serves the kiosk dashboards on :8123";
    };
    "192.168.22.200" = {
      name = "kiosk-gene-desk";
      dhcpReservation = true;
      note = "WiFi";
    };
    "192.168.22.202" = {
      name = "kiosk-entryway";
      dhcpReservation = true;
      note = "WiFi";
    };

    # -- dmz: 192.168.23.0/30 --
    "192.168.23.2" = {
      name = "pigate";
      dhcpReservation = true;
      note = "also static in its config; reserved for nixos-anywhere installs; no Tailscale";
    };

    # -- observe: 192.168.23.96/27 (star1's containers) --
    "192.168.23.98".name = "star1-victorialogs";
    "192.168.23.99".name = "star1-syslog-vector";
    "192.168.23.100".name = "star1-victoriametrics";
    "192.168.23.101".name = "star1-grafana";
    "192.168.23.102".name = "star1-postgres";
    "192.168.23.103".name = "star1-tempo";

    # -- services: 192.168.23.128/25 (nixnuc and its containers) --
    "192.168.23.130" = {
      name = "nixnuc-services";
      note = "temporary: goes once nixnuc's last service moves into a container";
    };
    "192.168.23.131" = {
      name = "nn-immich";
      note = "nspawn container";
    };
    "192.168.23.132" = {
      name = "nn-im-kiosk";
      note = "nspawn container";
    };
  };

  # ---- Everything below is derived; edit `subnets`/`hosts` above. ----
  # builtins only (no nixpkgs lib), so flake.nix can import this file.

  # "192.168.23.130" -> 3232241538, so CIDR membership is integer math.
  ipToInt =
    ip:
    let
      octets = builtins.filter builtins.isString (builtins.split "\\." ip);
      parsed = map builtins.fromJSON octets;
    in
    # Each octet 0-255 with no leading zero: "010" would be a second
    # spelling of "10" (dodging the duplicate-key error) and isn't valid
    # JSON for builtins.fromJSON either.
    if
      builtins.match "(0|[1-9][0-9]{0,2})(\\.(0|[1-9][0-9]{0,2})){3}" ip == null
      || builtins.any (o: o > 255) parsed
    then
      throw "addresses.nix: '${ip}' is not an IPv4 address"
    else
      builtins.foldl' (acc: o: acc * 256 + o) 0 parsed;

  pow2 = n: if n == 0 then 1 else 2 * pow2 (n - 1);

  # Pads a string with spaces to width w, for `table`.
  pad = w: s: if builtins.stringLength s >= w then s else pad w "${s} ";

  # Each subnet plus network/prefixLength/size from its cidr.
  subnetsWithCidr = builtins.mapAttrs (
    _: subnet:
    let
      parts = builtins.filter builtins.isString (builtins.split "/" subnet.cidr);
      prefixLength = builtins.fromJSON (builtins.elemAt parts 1);
    in
    subnet
    // {
      # The UDM SE is the DNS server on every network, at the gateway
      # address.
      dns = subnet.gateway;
      network = builtins.elemAt parts 0;
      inherit prefixLength;
      size = pow2 (32 - prefixLength);
    }
  ) subnets;

  # True when ip is a usable host address in the subnet. Network and
  # broadcast addresses count as outside: neither can be assigned.
  inSubnet =
    subnet: ip:
    let
      offset = ipToInt ip - ipToInt subnet.network;
    in
    offset > 0 && offset < subnet.size - 1;

  # Ids of every subnet containing ip (should be exactly one).
  subnetsOf =
    ip: builtins.filter (id: inSubnet subnetsWithCidr.${id} ip) (builtins.attrNames subnets);

  # Every host as { ip; name; note; dhcpReservation; subnet; }, sorted
  # numerically by IP.
  sorted = builtins.sort (a: b: ipToInt a.ip < ipToInt b.ip) (
    builtins.attrValues (
      builtins.mapAttrs (ip: h: {
        inherit ip;
        inherit (h) name;
        note = h.note or "";
        dhcpReservation = h.dhcpReservation or false;
        subnet = builtins.head (subnetsOf ip ++ [ "?" ]);
      }) hosts
    )
  );

  # True when ip falls inside the subnet's DHCP pool (start..end
  # inclusive); always false for a static-only subnet (dhcp = null).
  inPool =
    subnet: ip:
    subnet.dhcp != null
    && ipToInt ip >= ipToInt subnet.dhcp.start
    && ipToInt ip <= ipToInt subnet.dhcp.end;

  subnetsWithPool = builtins.filter (id: subnets.${id}.dhcp != null) (builtins.attrNames subnets);

  gateways = builtins.attrValues (builtins.mapAttrs (_: s: s.gateway) subnets);

  # Values that occur more than once in a list of strings.
  duplicates =
    xs:
    let
      groups = builtins.groupBy (x: x) xs;
    in
    builtins.filter (x: builtins.length groups.${x} > 1) (builtins.attrNames groups);

  checks =
    let
      list = builtins.concatStringsSep ", ";
      fail = msg: throw "addresses.nix: ${msg}";
      dupNames = duplicates (map (h: h.name) sorted);
      gatewayHosts = builtins.filter (ip: hosts ? ${ip}) gateways;
      # Gateways must be inside their own subnet specifically.
      badGateways = builtins.filter (id: !(inSubnet subnetsWithCidr.${id} subnets.${id}.gateway)) (
        builtins.attrNames subnets
      );
      # Hosts outside every subnet, or inside overlapping ones.
      badHosts = builtins.filter (ip: builtins.length (subnetsOf ip) != 1) (builtins.attrNames hosts);
      # A pool's start and end must sit inside its subnet, in order.
      badPools = builtins.filter (
        id:
        let
          s = subnetsWithCidr.${id};
        in
        !(inSubnet s s.dhcp.start && inSubnet s s.dhcp.end && ipToInt s.dhcp.start <= ipToInt s.dhcp.end)
      ) subnetsWithPool;
      # An address inside a DHCP pool that isn't a reservation: the UDM
      # could lease it to some other device.
      unreservedInPool = map (h: h.ip) (
        builtins.filter (
          h: subnets ? ${h.subnet} && inPool subnetsWithCidr.${h.subnet} h.ip && !h.dhcpReservation
        ) sorted
      );
      # Gateways inside their own pool would be just as unsafe.
      gatewaysInPool = builtins.filter (id: inPool subnetsWithCidr.${id} subnets.${id}.gateway) (
        builtins.attrNames subnets
      );
      # No two subnets may share addresses (catches a CIDR typo that
      # widens one network over another, even with no host in between).
      overlapping =
        let
          ids = builtins.attrNames subnets;
          first = id: ipToInt subnetsWithCidr.${id}.network;
          last = id: first id + subnetsWithCidr.${id}.size - 1;
        in
        builtins.concatMap (
          a: map (b: "${a}/${b}") (builtins.filter (b: a < b && first a <= last b && first b <= last a) ids)
        ) ids;
      # cidr must name a network address ("192.168.23.100/27" is a typo).
      badNetworks = builtins.filter (
        id:
        let
          s = subnetsWithCidr.${id};
          n = ipToInt s.network;
        in
        n - (n / s.size) * s.size != 0
      ) (builtins.attrNames subnets);
    in
    if dupNames != [ ] then
      fail "name used more than once (names must be unique across all subnets): ${list dupNames}"
    else if badNetworks != [ ] then
      fail "cidr is not a network address, subnet: ${list badNetworks}"
    else if overlapping != [ ] then
      fail "subnets overlap: ${list overlapping}"
    else if badGateways != [ ] then
      fail "gateway outside its own subnet's cidr, subnet: ${list badGateways}"
    else if gatewayHosts != [ ] then
      fail "gateway also listed in hosts: ${list gatewayHosts}"
    else if badHosts != [ ] then
      fail "host not inside exactly one subnet: ${list badHosts}"
    else if badPools != [ ] then
      fail "dhcp pool not inside its subnet (or start after end), subnet: ${list badPools}"
    else if gatewaysInPool != [ ] then
      fail "gateway inside its own DHCP pool, subnet: ${list gatewaysInPool}"
    else if unreservedInPool != [ ] then
      fail "inside a DHCP pool but not `dhcpReservation = true` (pick an address outside the pool, or reserve it in UniFi and mark it): ${list unreservedInPool}"
    else
      true;
in
# `assert` runs the checks the first time anything reads this value.
assert checks;
{
  # name -> IP across every subnet, e.g. byName.pigate = "192.168.23.2".
  byName = builtins.listToAttrs (
    map (h: {
      inherit (h) name;
      value = h.ip;
    }) sorted
  );

  # id -> the subnet, with dns, network, prefixLength and size added, plus
  # its hosts in IP order, e.g. subnets.services.prefixLength = 25.
  subnets = builtins.mapAttrs (
    id: s: s // { hosts = builtins.filter (h: h.subnet == id) sorted; }
  ) subnetsWithCidr;

  # The human-readable map, sorted by IP, with gateways and the start
  # and end of each DHCP pool as rows of their own; see the top of the
  # file.
  table =
    let
      row =
        ip: subnet: name: note:
        "${pad 16 ip} ${pad 9 subnet} ${pad 22 name} ${note}\n";
      hostRows = map (h: {
        inherit (h) ip subnet name;
        note =
          if h.dhcpReservation then
            "DHCP reservation" + (if h.note == "" then "" else "; ${h.note}")
          else
            h.note;
      }) sorted;
      gatewayRows = map (id: {
        ip = subnets.${id}.gateway;
        subnet = id;
        name = "(gateway)";
        note = "UDM SE, VLAN ${toString subnets.${id}.vlan}";
      }) (builtins.attrNames subnets);
      poolRows =
        edge: label:
        map (id: {
          ip = subnets.${id}.dhcp.${edge};
          subnet = id;
          name = label;
          note = "";
        }) subnetsWithPool;
    in
    row "IP" "SUBNET" "NAME" "NOTE"
    + builtins.concatStringsSep "" (
      map (r: row r.ip r.subnet r.name r.note) (
        # builtins.sort is stable, so at a shared address the pool's
        # start row comes before the host and its end row after.
        builtins.sort (a: b: ipToInt a.ip < ipToInt b.ip) (
          poolRows "start" "(DHCP pool start)" ++ gatewayRows ++ hostRows ++ poolRows "end" "(DHCP pool end)"
        )
      )
    );
}
