# Shared baseline for nixnuc's NixOS (systemd-nspawn) containers on the
# br-apps bridge (nspawn-addresses.nix) - the same shape as star1's
# containers/common.nix. Each container's own config imports this and
# adds only what's specific to it: its address, its firewall ports and
# the service it runs. Not for the OCI/podman containers in this folder.
let
  addrs = import ./nspawn-addresses.nix;
in
{
  system.stateVersion = "26.11";

  networking = {
    # networkd needs the interface a default route attaches to named
    # explicitly. "eth0", not nspawn's "host0": nixos-containers renames
    # host0 to eth0 whenever hostBridge is set (see star1's common.nix).
    defaultGateway = {
      address = addrs.gateway;
      interface = "eth0";
    };
    # The UDM again - no DHCP here to learn a resolver from, and
    # useHostResolvConf is off below.
    nameservers = [ addrs.gateway ];
    useDHCP = false;
    # The container would otherwise copy the host's resolv.conf, which
    # systemd-resolved (below) can't coexist with.
    useHostResolvConf = false;
    useNetworkd = true;
  };

  services.resolved.enable = true;
}
