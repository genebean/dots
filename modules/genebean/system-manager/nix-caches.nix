let
  caches = import ../data/nix-caches.nix;
in
{
  # Same extra caches as the NixOS and darwin hosts, as nix.settings: on
  # home-manager-only hosts system-manager's nix module renders the whole
  # /etc/nix/nix.conf (see modules/hosts/home-manager-only/system.nix).
  nix.settings = {
    extra-substituters = caches.substituters;
    extra-trusted-public-keys = caches.trustedPublicKeys;
  };

  # The installer's nix-daemon only reads nix.conf at startup, and nothing
  # restarts it on a system-manager switch, so restart it whenever the file
  # changes - new caches and settings then apply without a manual restart.
  systemd.paths.nix-daemon-reload = {
    wantedBy = [ "system-manager.target" ];
    pathConfig.PathChanged = "/etc/nix/nix.conf";
  };

  systemd.services.nix-daemon-reload = {
    description = "Restart nix-daemon after nix.conf changes";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "/usr/bin/systemctl restart nix-daemon.service";
    };
  };
}
