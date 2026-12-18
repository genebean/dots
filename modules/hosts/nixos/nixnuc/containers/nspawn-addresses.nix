# Addressing for nixnuc's NixOS (systemd-nspawn) containers - plain data,
# not a module. The containers sit on VLAN 2332, the services VLAN pigate
# already reaches nixnuc on (192.168.23.128/25, UDM SE at .129, nixnuc
# itself at .130), through the br-apps bridge (nspawn-network.nix).
#
# Read by nspawn-network.nix (the bridge, nixnuc's own address on it and
# the bridge filters), nspawn-common.nix (every container's gateway and
# DNS) and each container file (its own address and MAC). pigate keeps its own copy of the
# addresses it proxies to (pigate/default.nix), since hosts never import
# each other's files.
#
# To add a container: give it the next free address in `addresses` and
# the next MAC in `macAddresses`, set both on its eth0, attach it with
# `hostBridge = addrs.bridge; privateNetwork = true;`, import
# nspawn-common.nix in its config, and open its own ports in its own
# firewall (see immich.nix). Its name must be at most 12 characters.
#
# TODO(owner): the container addresses aren't chosen yet. Those marked
# TODO are placeholders from 192.0.2.0/24, the documentation range,
# which routes nowhere; nspawn-network.nix and pigate refuse to build
# while any is still a placeholder. Pick free addresses in .131-.254
# that the UDM won't hand out by DHCP on this VLAN.
{
  addresses = {
    immich = "192.0.2.10"; # TODO
    immich-kiosk = "192.0.2.11"; # TODO
  };
  # At most 15 characters (IFNAMSIZ): a longer name passes evaluation but
  # the bridge silently fails to create - star1's first try,
  # br-observability, did.
  bridge = "br-apps";
  # The UDM SE: gateway and DNS for VLAN 2332.
  gateway = "192.168.23.129";
  # Each container's eth0 MAC, set in its own config. nixnuc's bridge
  # filter (nspawn-network.nix) accepts a container's frames only from
  # this MAC and its address above, and drops everything from a container
  # missing here. Locally administered (02:...), so they can't clash with
  # a real NIC's; 6e:6e is just "nn" for nixnuc.
  macAddresses = {
    immich = "02:6e:6e:00:00:01";
    immich-kiosk = "02:6e:6e:00:00:02";
  };
  # nixnuc's own address on the VLAN, which nginx, cup-collector and the
  # rest listen on. Temporary: it goes once nixnuc's last service has
  # moved into a container (Beads epic agents-beads-collaboration-pvb).
  hostAddress = "192.168.23.130";
  prefixLength = 25;
}
