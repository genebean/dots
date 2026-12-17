{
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
    ./ports.nix
    ./post-install
    ../../../shared/nixos/auditd.nix
    ../../../shared/nixos/crowdsec.nix
    ../../../shared/nixos/fail2ban-nginx.nix
    ../../../shared/nixos/log-shipping.nix
  ];

  system.stateVersion = "24.05";

  boot.loader.grub = {
    # no need to set devices, disko will add all devices that have a
    # EF02 partition to the list already
    # devices = [ ];
    efiSupport = true;
    efiInstallAsRemovable = true;
  };

  environment.systemPackages = with pkgs; [
    podman-tui # status of containers in the terminal
    podman-compose
  ];

  networking = {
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

    hostId = "85d0e6cb"; # head -c4 /dev/urandom | od -A none -t x4

    networkmanager.enable = true;

    # Short tailnet names (e.g. `nixnuc`) - Tailscale used to supply this
    # search domain through systemd-resolved, which is off here (see
    # services.knot-resolver below).
    search = [ config.private-flake.tailnetDomain ];
  };

  programs.mtr.enable = true;

  services = {
    fail2ban = {
      enable = true;
      # sshd jail comes enabled by default from the fail2ban package itself.
      # nginx-http-auth/nginx-botsearch jails come from
      # ../../../shared/nixos/fail2ban-nginx.nix (imported above). WordPress
      # already has its own dedicated jails (post-install/wordpress.nix).
      # These two cover the mail stack (private-flake's email.nix,
      # simple-nixos-mailserver - unit names confirmed via `nix eval` against
      # config.systemd.services, not guessed) which had zero jail coverage
      # despite fail2ban.enable already being true here.
      jails = {
        "postfix" = ''
          enabled      = true
          filter       = postfix
          backend      = systemd
          journalmatch = _SYSTEMD_UNIT=postfix.service
          maxretry     = 5
          findtime     = 600
          bantime      = 3600
        '';
        "dovecot" = ''
          enabled      = true
          filter       = dovecot
          backend      = systemd
          journalmatch = _SYSTEMD_UNIT=dovecot.service
          maxretry     = 5
          findtime     = 600
          bantime      = 3600
        '';
      };
    };
    # This host's system resolver: local, caching, recursive and
    # DNSSEC-validating, as the mail stack (private-flake's email.nix)
    # needs. rspamd's DNSBL/URIBL lookups get refused when they come
    # through big shared resolvers, and postfix's outbound DANE checks
    # need validated answers - this is about other domains' DNS, not ours.
    # simple-nixos-mailserver asserts such a resolver exists; it used to
    # enable kresd (Knot Resolver 5) itself via localDnsResolver, which
    # 26.11 removed, and recommends Knot Resolver 6 instead.
    #
    # It has to be the resolver resolv.conf points at, not just running:
    # with systemd-resolved on (the default once systemd.network is
    # enabled, as private-flake's shared Hetzner network module does),
    # resolv.conf pointed at resolved's stub, which forwarded to Hetzner's
    # resolvers with DNSSEC off - the old kresd sat unused. So resolved is
    # off below, and this listens on loopback only (module default) with
    # resolv.conf pointed at it (useLocalResolver, also a module default).
    #
    # Tailnet names (umbrel, nixnuc, homeassistant-lc, used elsewhere in
    # this host's config) used to resolve through resolved too. They are
    # forwarded to Tailscale's MagicDNS resolver instead; it is a resolver,
    # not an authoritative server, and its answers are unsigned, so only
    # DNSSEC is turned off for that subtree.
    knot-resolver = {
      enable = true;
      settings.forward = [
        {
          options.dnssec = false;
          servers = [ "100.100.100.100" ];
          subtree = [ config.private-flake.tailnetDomain ];
        }
      ];
    };
    logrotate.enable = true;
    ntopng = {
      enable = false;
      interfaces = [
        "enp1s0"
        "tailscale0"
      ];
    };
    openssh.settings = {
      # require public key authentication for better security
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
    postgresql = {
      enable = true;
      package = pkgs.postgresql_16;
    };
    postgresqlBackup = {
      enable = true;
      backupAll = true;
      startAt = "*-*-* 23:00:00";
    };
    # Off so knot-resolver (above) is the system resolver; the mailserver
    # also warns while resolved is on, since NixOS ships it with DNSSEC
    # validation disabled.
    resolved.enable = false;
    # Keeps Tailscale from rewriting /etc/resolv.conf to point at MagicDNS
    # now that there is no resolved for it to plug into; knot-resolver
    # forwards tailnet names to MagicDNS itself.
    tailscale.extraSetFlags = [ "--accept-dns=false" ];
    uptime-kuma = {
      enable = true;
      settings = {
        UPTIME_KUMA_HOST = "127.0.0.1";
        #UPTIME_KUMA_PORT = "3001";
      };
    };
  };

  # Units that look names up the moment they start must wait for
  # knot-resolver (above) to answer. They only order after
  # network-online.target, and knot-resolver starts at that same point
  # rather than early in boot the way resolved did - so on the first
  # 26.11 boot crowdsec-setup (hub update) and podman-emqx (pulling a new
  # image tag) both ran a few seconds before it was ready and failed
  # their lookups. knot-resolver orders itself before nss-lookup.target
  # and only reports ready once it is serving, so that target means
  # "names resolve now".
  systemd.services = {
    crowdsec-setup = {
      after = [ "nss-lookup.target" ];
      wants = [ "nss-lookup.target" ];
    };
    podman-emqx = {
      after = [ "nss-lookup.target" ];
      wants = [ "nss-lookup.target" ];
    };
  };

  users.users.${username} = {
    isNormalUser = true;
    description = "Gene Liverman";
    extraGroups = [
      "networkmanager"
      "wheel"
    ];
    linger = true;
  };
}
