# Baseline NixOS config for nixnuc's systemd-nspawn containers on the
# br-apps bridge - the same shape as star1's containers/common.nix.
# nspawn-network.nix imports it into each of them, along with the
# container's own address. Not for the OCI/podman containers in this
# folder.
{ addresses, ... }:
{
  system.stateVersion = "26.11";

  networking = {
    # networkd needs the interface a default route attaches to named
    # explicitly. "eth0", not nspawn's "host0": nixos-containers renames
    # host0 to eth0 whenever hostBridge is set (see star1's common.nix).
    defaultGateway = {
      address = addresses.subnets.services.gateway; # UDM SE, VLAN 2332
      interface = "eth0";
    };
    # The UDM again - no DHCP here to learn a resolver from, and
    # useHostResolvConf is off below.
    nameservers = [ addresses.subnets.services.dns ];
    useDHCP = false;
    # The container would otherwise copy the host's resolv.conf, which
    # systemd-resolved (below) can't coexist with.
    useHostResolvConf = false;
    useNetworkd = true;
  };

  services.resolved.enable = true;
}
