{
  addresses,
  config,
  lib,
  pkgs,
  username,
  ...
}:
let
  # nixnuc's services-VLAN IP - where every backend app this host proxies
  # to actually listens. Not nixnuc's general LAN IP: that's a deliberate
  # segmentation choice (VLAN 2332, see
  # modules/hosts/nixos/nixnuc/containers/nspawn-network.nix) so
  # DMZ-originated traffic never touches the trusted LAN directly, only
  # this narrower UniFi-firewalled zone.
  backend_ip = addresses.byName.nixnuc-services;
  home_domain = "home.technicalissues.us";
  # The two kiosks (IoT VLAN), which reach this host routed by the UDM,
  # not NATed, so nginx sees these addresses; see immich-kiosk below.
  kiosk_entryway_ip = addresses.byName.kiosk-entryway;
  kiosk_gene_desk_ip = addresses.byName.kiosk-gene-desk;
  # nixnuc's NixOS containers, on the same services VLAN as backend_ip
  # (through nixnuc's br-apps bridge), each with its own address and
  # firewall.
  nn_im_kiosk_ip = addresses.byName.nn-im-kiosk;
  nn_immich_ip = addresses.byName.nn-immich;
  # star1's containers, on their own "observability" VLAN (2331,
  # 192.168.23.96/27) - a separate trust domain from nixnuc's backend_ip
  # above, not just a different host.
  star1_grafana_ip = addresses.byName.star1-grafana;
  star1_tempo_ip = addresses.byName.star1-tempo;
  star1_victorialogs_ip = addresses.byName.star1-victorialogs;
  star1_victoriametrics_ip = addresses.byName.star1-victoriametrics;
in
{
  imports = [
    ./disko.nix
    ../../../shared/nixos/crowdsec.nix
    ../../../shared/nixos/fail2ban-nginx.nix
    ../../../shared/nixos/lets-encrypt.nix
    ../../../shared/nixos/log-shipping.nix
  ];

  system.stateVersion = "26.05";

  boot = {
    loader.raspberry-pi = {
      enable = true;
      variant = "4";
      # bootloader defaults to "uboot" for variant 4
    };
    # SD card write endurance: targeted tmpfs for the hot paths (CrowdSec/
    # fail2ban's SQLite DBs, nginx's logs, below), not full impermanence -
    # this is a gateway, not a kiosk.
    tmp.useTmpfs = true;
    kernel.sysctl."net.ipv4.ip_forward" = 0; # pigate is not a router itself
  };

  # Confirmed live: nginx got OOM-killed repeatedly (0B swap existing, a
  # burst of concurrent CI pushes through its proxy_pass to attic was
  # enough to tip it over) - no real disk swap device though, to keep the
  # same SD card write endurance concern as boot.tmp.useTmpfs above. zram
  # (RAM-only compressed swap) gives OOM headroom without touching the SD
  # card at all - zswap would need a real disk-backed swap device behind
  # it, which this host deliberately doesn't have.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
  };

  environment.systemPackages = with pkgs; [
    libraspberrypi
    raspberrypi-eeprom
  ];

  # Not part of genebean.kiosk-hardware: nixpkgs.overlays helps construct
  # `pkgs` itself, so gating it behind a cfg.enable check creates a genuine
  # circular dependency - see kiosk-gene-desk/default.nix, which hit this
  # first. Generic nixos-raspberrypi fix, not kiosk-specific; stays
  # per-host, unconditional.
  nixpkgs.overlays = [
    (_final: super: {
      makeModulesClosure = x: super.makeModulesClosure (x // { allowMissing = true; });
    })
  ];

  # No nix.buildMachines: this Pi should never build packages. Every deploy
  # pulls its closure from Attic, which `nix run .#cache-host -- pigate`
  # fills first (building on hetznix02) - see README.md's "Pre-seeding the
  # Attic cache". A buildMachines entry here would need a root SSH key on
  # the Pi that nothing provisions, so it only ever failed.

  ##########################################################################
  #                                                                        #
  #  DMZ networking: a dedicated untagged access port on the UniFi, no    #
  #  VLAN tagging needed here. pigate is not a router itself - the UniFi  #
  #  does all forwarding between zones, including DMZ -> Services for     #
  #  every backend proxied below.                                         #
  #                                                                        #
  ##########################################################################
  networking = {
    useDHCP = false;
    networkmanager.enable = false;
    useNetworkd = true;
    # end0, not eth0 - confirmed live via `ip a` on real hardware: Pi
    # 4/BCM2711's onboard NIC enumerates under this name with NixOS's
    # predictable interface naming, not the traditional eth0.
    interfaces.end0.ipv4.addresses = [
      {
        address = addresses.byName.pigate;
        inherit (addresses.subnets.dmz) prefixLength;
      }
    ];
    defaultGateway = {
      address = addresses.subnets.dmz.gateway;
      interface = "end0";
    };
    nameservers = [ addresses.subnets.dmz.dns ]; # UniFi as DNS server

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
  };

  ##########################################################################
  #                                                                        #
  #  journald volatile since nothing here needs to survive a reboot and   #
  #  logs ship elsewhere soon anyway. ACME renewal writes are low-        #
  #  frequency (~60 days) and stay on the real f2fs root along with /etc  #
  #  and NixOS generations.                                               #
  #                                                                        #
  #  /var/lib/crowdsec deliberately NOT tmpfs, unlike fail2ban/nginx       #
  #  below - confirmed live this breaks CrowdSec outright. It expects to   #
  #  bootstrap its own directory tree once (data/, data/hub/ collection    #
  #  definitions, etc.) and keep it across reboots; wiping the whole       #
  #  thing every boot doesn't just lose state, CrowdSec doesn't know how   #
  #  to recreate the structure from scratch and fails to start entirely.   #
  #  The actual write-heavy part is the decisions/alerts sqlite db, not    #
  #  the mostly-static hub/ data - in dry-run mode (no community          #
  #  blocklist, local-decisions-only) that write volume is low enough not  #
  #  to need this. Revisit with a narrower fix (e.g. just the db file) if  #
  #  SD wear turns out to be a real measured problem later.               #
  #                                                                        #
  ##########################################################################
  # Confirmed live: the nixpkgs-unstable crowdsec module's various units
  # (crowdsec-setup.service, crowdsec-firewall-bouncer-register.service)
  # don't reliably create /var/lib/crowdsec themselves before needing it -
  # this had only ever worked by accident because the now-removed tmpfs
  # mount above guaranteed the directory existed as a side effect.
  # Type `d` (create-if-missing), not `z` - no "unsafe path transition"
  # concern here since /var/lib is root-owned throughout, unlike the
  # /home/<user>/.config case elsewhere in this file.
  systemd.tmpfiles.rules = [
    "d /var/lib/crowdsec 0750 crowdsec crowdsec -"
    "d /var/lib/crowdsec/data 0750 crowdsec crowdsec -"
  ];

  fileSystems = {
    "/var/lib/fail2ban" = {
      fsType = "tmpfs";
      options = [
        "size=32M"
        "mode=0750"
      ];
    };
    "/var/log/nginx" = {
      fsType = "tmpfs";
      # uid/gid required - same bug class as crowdsec's tmpfs above,
      # confirmed live: without this the mount defaults to root:root and
      # logrotate's own permission-check phase (which runs as nginx:nginx
      # for this log stanza) can't even stat the files, failing
      # logrotate-checkconf.service. nginx itself is unaffected (its
      # master process runs as root and writes the files directly), this
      # only broke the periodic rotation check.
      options = [
        "size=128M"
        "mode=0750"
        "uid=nginx"
        "gid=nginx"
      ];
    };
  };

  # Every vhost this host's own nginx serves, pointed back at this host's
  # own DMZ IP - generated rather than hand-added one at a time, same
  # workaround nixnuc's existing id.${home_domain} extraHosts entry uses:
  # nginx doesn't route SNI correctly on loopback, and each vhost's public
  # hostname resolves to this host's own public IP, so a same-host caller
  # (pigate's own vmagent push below, today; anything else later) would
  # otherwise depend on the UniFi's hairpin NAT behavior instead of just
  # reaching this host's own nginx directly.
  networking.extraHosts = lib.concatMapStrings (name: "${addresses.byName.pigate} ${name}\n") (
    builtins.attrNames config.services.nginx.virtualHosts
  );

  services = {
    fail2ban.enable = true; # jails come from ../../../shared/nixos/fail2ban-nginx.nix

    # Volatile journal - see the tmpfs/SD-wear note above fileSystems.
    # Typed settings rather than extraConfig, which 26.11 removed.
    journald.settings.Journal = {
      RuntimeMaxUse = "128M";
      Storage = "volatile";
    };

    # Vector already ships this file's content durably to VictoriaLogs
    # (log-shipping.nix) - the tmpfs copy above (fileSystems."/var/log/nginx",
    # 128M, there to protect the SD card from write wear) only needs to be a
    # short-lived local buffer now, not months of retention. Upstream
    # nixpkgs' own nginx module defaults (weekly rotation, rotate 26,
    # delaycompress) assume logs live on real disk - on this tmpfs they
    # filled the entire budget with a single uncompressed weekly rotation
    # (confirmed live, 2026-12-03: the rotated file was exactly 128MiB, and
    # every write to the live access.log had been silently failing with
    # ENOSPC for who knows how long before this was noticed). Daily
    # rotation with no compression delay and only 3 days kept locally fits
    # the budget with real headroom; `size` is a safety net in case traffic
    # spikes faster than the daily check catches.
    logrotate.settings.nginx = {
      delaycompress = false;
      frequency = "daily";
      rotate = 3;
      size = "20M";
    };

    # Matches every other NixOS host's explicit declaration (nixnuc, star1,
    # tcan-left, rainbow-planet) - already nixpkgs-26.05's default without
    # this, but that's an implicit, undeclared default worth pinning down
    # explicitly rather than relying on it silently staying that way.
    resolved.enable = true;

    # Same fleet-wide push pattern every other host uses (see
    # kiosk-entryway/monitoring.nix) - shared vmagent_push_pw secret, same
    # public hostname/endpoint, no bespoke auth-bypass. pigate becomes a
    # recipient of modules/shared/secrets.yaml like every other host once
    # onboarded (README.md's "Adding a NixOS host" step 8), so this needs
    # no new secret of its own.
    prometheus.exporters.node = {
      enable = true;
      listenAddress = "127.0.0.1";
      inherit (config.genebean.ports.node-exporter) port;
    };
    vmagent = {
      enable = true;
      prometheusConfig = {
        scrape_configs = [
          {
            job_name = "node";
            static_configs = [
              { targets = [ "127.0.0.1:${toString config.genebean.ports.node-exporter.port}" ]; }
            ];
            relabel_configs = [
              {
                target_label = "instance";
                replacement = config.networking.hostName;
              }
            ];
          }
        ];
      };
      remoteWrite = {
        basicAuthUsername = "metricsshipper";
        basicAuthPasswordFile = config.sops.secrets.vmagent_push_pw.path;
        url = "https://monitoring.${home_domain}/remotewrite";
      };
    };

    ##########################################################################
    #                                                                        #
    #  nginx: edge/TLS termination for the whole fleet's public vhosts.     #
    #  Every vhost proxies straight to the backend app's own port on       #
    #  nixnuc's services-VLAN IP, EXCEPT nextcloud/newspaper/podcasts,      #
    #  which proxy to nixnuc's own (trimmed, plain-HTTP) nginx on port 80   #
    #  instead - those three assume something co-located with nginx        #
    #  itself (php-fpm socket, oauth2-proxy's nginx integration, local      #
    #  static files) that can't just become a plain app-port proxy. See    #
    #  modules/hosts/nixos/nixnuc/default.nix for that trimmed nginx.       #
    #                                                                        #
    ##########################################################################
    nginx = {
      enable = true;
      recommendedGzipSettings = true;
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = true;
      appendHttpConfig = ''
        # nginx's default buffers the entire client request body in memory
        # (or a temp file) before forwarding it upstream - expensive under
        # concurrent load for anything that receives large uploads (attic's
        # own chunk pushes, but also any vhost here handling photo/video
        # uploads - immich, immich-kiosk, nextcloud, audiobookshelf,
        # cup-collector's cups vhost). Confirmed live: this contributed to
        # nginx getting OOM-killed under a burst of concurrent CI pushes.
        # Off globally streams the body straight through instead - the
        # tradeoff (nginx can't transparently retry a failed upstream after
        # streaming has started) doesn't matter here since every vhost has
        # exactly one upstream, not a load-balanced pool.
        proxy_request_buffering off;

        # Add HSTS header with preloading to HTTPS requests.
        # Adding this header to HTTP requests is discouraged
        map $scheme $hsts_header {
            https   "max-age=31536000;";
        }
        add_header Strict-Transport-Security $hsts_header;

        # tempo.${home_domain}'s "/" location (below) needs to send the
        # exact same request to one of two different nginx directives
        # depending on what's inside it - Grafana's Tempo datasource
        # reuses this single URL for both plain HTTP/1.1 REST calls
        # (search, tag lookups, trace fetch) AND gRPC-framed streaming
        # calls (TraceQL search/metrics streaming), and unlike REST,
        # gRPC has no concept of a URL path prefix to route on - every
        # gRPC call's :path is fixed by its proto method name
        # (e.g. /tempopb.StreamingQuerier/Search), so content-type is
        # the only thing available to tell the two apart at this single
        # shared location. ~^application/grpc (not an exact match) also
        # catches the application/grpc+proto and application/grpc+json
        # variants real gRPC clients can send.
        map $http_content_type $tempo_is_grpc {
            default 0;
            "~^application/grpc" 1;
        }

        # Rate-limit the ytdlfin health endpoint so unauthenticated bots
        # can't hammer it. Uptime Kuma polls once per minute; 6r/m gives
        # comfortable headroom while still blocking floods.
        limit_req_zone $binary_remote_addr zone=ytdlfin_health:1m rate=6r/m;

        # Mealie has no built-in rate limiting at all on its API (confirmed
        # from Mealie's own security docs, which explicitly recommend doing
        # this at the reverse proxy) - no fail2ban filter needed/available,
        # this covers the same ground at the nginx layer instead.
        limit_req_zone $binary_remote_addr zone=mealie_login:1m rate=10r/m;

        # General per-IP connection cap, fleet-wide (not endpoint-specific
        # like the two zones above) - this is the internet-facing side of
        # a resource-constrained Pi 4, so a basic connection-flood defense
        # belongs here regardless of which vhost gets hit. Originally set
        # to 40 on the (wrong) assumption that this only needed headroom
        # for a single browser/API client's own connections - confirmed
        # live (2026-12-09) that this bucket is shared fleet-wide across
        # every vhost per source IP, so a household with multiple
        # devices/tabs open against pigate at once (e.g. one browser's SPA
        # page load fetching dozens of assets, plus other household
        # traffic to other vhosts, all behind the same home NAT IP) can
        # legitimately exceed 40, which nginx surfaces as a bare 503 (text/
        # html) on whichever requests tip over the cap - including for
        # requests expecting JS, which browsers then refuse to execute.
        # 200 keeps real flood protection (hundreds of connections from one
        # IP is not normal multi-device browsing) with real headroom.
        limit_conn_zone $binary_remote_addr zone=perip:10m;
        limit_conn perip 200;
      '';
      virtualHosts = {
        "${home_domain}" = {
          default = true;
          serverAliases = [
            "nix-tester.${home_domain}"
          ];
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          # Served from a file rather than an inline `return 200 '...'`:
          # since 26.11, NixOS's writeNginxConfig runs `sed 's/ ;/;/g'`
          # over the whole generated nginx.conf, quoted strings included,
          # which silently turned "world ;)" into "world;)" and broke the
          # Uptime Kuma keyword check on this page. try_files keeps the
          # old catch-all behaviour (any path returns this page), and nginx
          # now sets text/html itself from the .html extension.
          locations."/" = {
            root = pkgs.writeTextDir "index.html" "<h1>Hello world ;)</h1>\n";
            tryFiles = "/index.html =404";
          };
          locations."/server_status" = {
            extraConfig = ''
              stub_status;
              allow 127.0.0.1;
              deny all;
            '';
          };
        };
        "ab.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyWebsockets = true;
          locations."/".proxyPass =
            "http://${backend_ip}:${toString config.genebean.ports.audiobookshelf.port}";
          extraConfig = ''
            client_max_body_size 0;
          '';
        };
        "attic.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:${toString config.genebean.ports.attic.port}";
          extraConfig = ''
            client_max_body_size 0;
          '';
        };
        "atuin.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:${toString config.genebean.ports.atuin.port}";
        };
        "buzz.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations = {
            "/" = {
              proxyPass = "http://${backend_ip}:${toString config.genebean.ports.buzz-relay.port}";
              proxyWebsockets = true;
            };
            "/pair" = {
              proxyPass = "http://${backend_ip}:${toString config.genebean.ports.buzz-pair-relay.port}";
              proxyWebsockets = true;
            };
          };
        };
        # cup-collector keeps its own embedded nginx/locations (nixnuc's
        # cup-collector.nix overrides just its listen/ACME to plain HTTP on
        # the services VLAN) - this is the same proxy-to-nixnuc's-own-nginx
        # pattern as nextcloud/podcasts below, not a direct app-port proxy.
        "cups.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:80";
          extraConfig = ''
            client_max_body_size 0;
          '';
        };
        "git.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:${toString config.genebean.ports.forgejo.port}";
          extraConfig = ''
            client_max_body_size 0;
          '';
        };
        "id.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:${toString config.genebean.ports.pocket-id.port}";
          extraConfig = ''
            proxy_busy_buffers_size   512k;
            proxy_buffers           4 512k;
            proxy_buffer_size         256k;
          '';
        };
        "immich.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${nn_immich_ip}:${toString config.genebean.ports.immich.port}";
          locations."/".proxyWebsockets = true;
          extraConfig = ''
            client_max_body_size 0;
            client_body_buffer_size 1024k;
            proxy_read_timeout 600s;
            proxy_send_timeout 600s;
            send_timeout       600s;
          '';
        };
        "immich-kiosk.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          basicAuthFile = config.sops.secrets.immich_kiosk_basic_auth.path;
          locations."/".proxyPass =
            "http://${nn_im_kiosk_ip}:${toString config.genebean.ports.immich-kiosk.port}";
          locations."/".proxyWebsockets = true;
          # The kiosks show Immich Kiosk in an iframe on a Home Assistant
          # dashboard, and an iframe can't answer the basic-auth prompt.
          # `satisfy any` lets a request in if it comes from a kiosk's
          # address OR passes basic auth; everyone else still gets the
          # prompt (`deny all` only removes the address route for them).
          extraConfig = ''
            satisfy any;
            allow ${kiosk_entryway_ip};
            allow ${kiosk_gene_desk_ip};
            deny all;
            client_max_body_size 0;
            proxy_read_timeout 600s;
            proxy_send_timeout 600s;
            send_timeout       600s;
          '';
        };
        "karakeep.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/" = {
            proxyPass = "http://${backend_ip}:${toString config.genebean.ports.karakeep.port}";
            proxyWebsockets = true;
          };
          extraConfig = ''
            client_max_body_size 100M;
          '';
        };
        "jellyfin.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations = {
            "/" = {
              proxyPass = "http://${backend_ip}:${toString config.genebean.ports.jellyfin.port}";
              extraConfig = ''
                proxy_buffering off;
                proxy_set_header X-Forwarded-Protocol $scheme;
              '';
            };
            "/socket" = {
              proxyPass = "http://${backend_ip}:${toString config.genebean.ports.jellyfin.port}";
              proxyWebsockets = true;
              extraConfig = ''
                proxy_set_header X-Forwarded-Protocol $scheme;
              '';
            };
          };
          extraConfig = ''
            client_max_body_size 20M;
          '';
        };
        "mealie.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations = {
            "/".proxyPass = "http://${backend_ip}:${toString config.genebean.ports.mealie.port}";
            "= /api/auth/token" = {
              proxyPass = "http://${backend_ip}:${toString config.genebean.ports.mealie.port}/api/auth/token";
              extraConfig = ''
                limit_req zone=mealie_login burst=3 nodelay;
              '';
            };
          };
          extraConfig = ''
            client_max_body_size 10M;
          '';
        };
        "monitoring.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations = {
            "/grafana/".proxyPass =
              "http://${star1_grafana_ip}:${toString config.genebean.ports.grafana.port}/grafana/";
            # Logs-ingestion path for the fleet's vector agents - mirrors
            # /remotewrite's shape exactly, just proxying to star1's
            # victorialogs container instead of nixnuc's VictoriaMetrics.
            # Its own dedicated basicAuthFile, a fully separate secret
            # from nginx_basic_auth below (not a second line in that same
            # htpasswd file) - it lives in modules/shared/secrets.yaml
            # instead of this host's own secrets.yaml purely so it could
            # be added without a dots checkout on pigate at the time. The
            # matching plaintext vector agents authenticate with is that
            # same shared file's logshipper_env.
            "/logsink" = {
              basicAuthFile = config.sops.secrets.logshipper_nginx_basic_auth.path;
              proxyPass = "http://${star1_victorialogs_ip}:${toString config.genebean.ports.victorialogs.port}/insert/jsonline";
            };
            # The fleet's existing metrics-ingestion path: other hosts'
            # vmagents push here (over Tailscale, unchanged by this move).
            # pigate's own metrics do NOT go through this - see
            # services.vmagent above.
            "/remotewrite" = {
              basicAuthFile = config.sops.secrets.nginx_basic_auth.path;
              proxyPass = "http://${star1_victoriametrics_ip}:${toString config.genebean.ports.victoriametrics.port}/api/v1/write";
              proxyWebsockets = true;
            };
          };
        };
        # Proxies to nixnuc's own trimmed nginx (plain HTTP, services VLAN)
        # instead of a backend app port directly - oauth2-proxy's nginx
        # integration (newspaper.nix) assumes it's co-located with the
        # nginx terminating this vhost, which is no longer pigate. See
        # modules/hosts/nixos/nixnuc/default.nix.
        "newspaper.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:80";
        };
        # Proxies to nixnuc's own trimmed nginx - services.nextcloud.nginx
        # assumes a co-located php-fpm socket, so Nextcloud keeps its own
        # local vhost on nixnuc rather than becoming a plain app-port proxy.
        "nextcloud.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:80";
        };
        # Proxies to nixnuc's own trimmed nginx - podcasts serves static
        # files straight off nixnuc's local disk, so it keeps its own local
        # vhost (basic auth enforced there too) rather than becoming a
        # plain app-port proxy.
        "podcasts.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:80";
        };
        # A dedicated vhost, not a /tempo subpath on monitoring.${home_domain}
        # above - a real protocol-level constraint, not a style choice.
        # gRPC targets are bare host:port with no URL-path concept at all
        # (every call's :path is fixed by its proto method name); a client
        # dialing https://monitoring.${home_domain}/tempo would still send
        # its gRPC calls to monitoring.${home_domain}:443 with no /tempo
        # prefix, landing on that vhost's own root instead of any /tempo
        # location block here. Giving Tempo its own vhost root sidesteps
        # this entirely - confirmed against Grafana's Tempo datasource
        # troubleshooting docs ("Grafana derives the gRPC connection for
        # streaming from the same URL" as the plain HTTP one) and basic
        # gRPC/HTTP2 semantics.
        #
        # basicAuthFile is deliberately NOT set here - star1-tempo's own
        # nginx (containers/tempo.nix on star1) already gates both the
        # REST and gRPC paths with the same credential; the Authorization
        # header passes through this hop unmodified (nginx forwards it by
        # default), so duplicating basic auth here would just be checked
        # twice for no benefit.
        #
        # The "/" location uses plain extraConfig, not the typed
        # locations."/".proxyPass option - ordering matters here (the
        # conditional grpc_pass must appear BEFORE the fallback proxy_pass
        # line, since nginx falls through to it only when the `if` above
        # didn't already complete the request), and the typed proxyPass
        # option would always place its own proxy_pass line first,
        # ahead of whatever extraConfig adds.
        "tempo.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          http2 = true;
          locations."/".extraConfig = ''
            if ($tempo_is_grpc) {
              grpc_pass grpc://${star1_tempo_ip}:${toString config.genebean.ports.tempo.port};
            }
            proxy_pass http://${star1_tempo_ip}:${toString config.genebean.ports.tempo.port};

            # Generous timeouts - a TraceQL search/metrics stream can
            # legitimately stay open far longer than nginx's 60s proxy/
            # grpc defaults, since it holds the connection while results
            # trickle in rather than returning one prompt response.
            grpc_read_timeout 300s;
            grpc_send_timeout 300s;
          '';
        };
        # social-reader-mcp-https stays on nixnuc (see its default.nix) -
        # it's LAN-only (restricted to tcan-left by source IP, never
        # internet-facing to begin with), so it has no business going
        # through the DMZ edge at all. Moving it here was a mistake in an
        # earlier pass of this work; reverted.
        "ytdlfin.${home_domain}" = {
          listen = [
            {
              inherit (config.genebean.ports.https) port;
              addr = "0.0.0.0";
              ssl = true;
            }
          ];
          enableACME = true;
          acmeRoot = null;
          forceSSL = true;
          locations."/".proxyPass = "http://${backend_ip}:${toString config.genebean.ports.ytdlfin.port}";
          locations."= /health" = {
            proxyPass = "http://${backend_ip}:${toString config.genebean.ports.ytdlfin.port}";
            extraConfig = ''
              limit_req zone=ytdlfin_health burst=3 nodelay;
            '';
          };
        };
      };
    };
  };

  ##########################################################################
  #                                                                        #
  #  OOM preference, not a hard resource cap. This Pi has 4G and nginx     #
  #  is this host's entire job - a hard MemoryMax here was actively        #
  #  counterproductive: confirmed live, nginx got cgroup-OOM-killed at     #
  #  ~512M under a burst of legitimate concurrent traffic (CI pushes),     #
  #  well short of what the host can actually offer it. Letting nginx     #
  #  use however much real memory it needs (zram swap above gives it      #
  #  more headroom too) while still preferring it as the sacrifice over   #
  #  sshd/crowdsec/fail2ban in a genuine system-wide OOM event is what     #
  #  OOMScoreAdjust alone does, without the artificial ceiling.           #
  #  Deliberately NOT touching crowdsec-firewall-bouncer's own sandboxing #
  #  here: it genuinely needs CAP_NET_ADMIN/CAP_NET_RAW to                #
  #  manage nftables, and over-sandboxing it would just break it. The     #
  #  tmpfs `size=` caps above (fileSystems."/var/lib/fail2ban" etc.) are   #
  #  already a resource bound in their own right - a flood that fills     #
  #  nginx's log tmpfs fails that write, it doesn't balloon past the cap. #
  #                                                                        #
  ##########################################################################
  systemd.services = {
    nginx.serviceConfig = {
      # Let nginx be the first thing killed under memory pressure, not
      # sshd/crowdsec/fail2ban below - it's the most replaceable (systemd
      # restarts it) and the most likely to be the actual source of
      # pressure in the first place (a flood).
      OOMScoreAdjust = 200;
    };
    sshd.serviceConfig.OOMScoreAdjust = -500; # protect management access

    # Seeding .config/sops/age/keys.txt via --extra-files (needed for
    # activation to succeed at all on first boot - see the sops comment
    # below) creates /home/gene, .config, .config/sops, and
    # .config/sops/age as root:root before NixOS's own home-directory
    # creation runs. A systemd.tmpfiles.rules `z` fix does NOT work around
    # this, confirmed live: systemd-tmpfiles has a hardcoded "unsafe path
    # transition" refusal (gene-owned parent -> root-owned child looks
    # like a symlink-attack vector) with no override, so the rule silently
    # never applies. A plain chown isn't subject to that refusal at all -
    # it's specific to systemd-tmpfiles' own codepath, not a kernel/
    # filesystem restriction - so a oneshot running one directly works.
    # Conditional and idempotent: only touches anything if .config is
    # still root-owned, so it's a no-op on every boot after the first.
    fix-config-ownership = {
      description = "Fix /home/${username}/.config ownership if extra-files left it root-owned";
      wantedBy = [ "multi-user.target" ];
      before = [ "home-manager-${username}.service" ];
      after = [ "local-fs.target" ];
      unitConfig.ConditionPathExists = "/home/${username}/.config";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        config_dir="/home/${username}/.config"
        owner="$(${pkgs.coreutils}/bin/stat -c %U "$config_dir")"
        if [ "$owner" = "root" ]; then
          ${pkgs.coreutils}/bin/chown -R ${username}:users "$config_dir"
        fi
      '';
    };
  };

  ##########################################################################
  #                                                                        #
  #  Secrets. NOT generated here - no age key, no secrets.yaml content.   #
  #  Per standing policy, secrets are generated/authored on or for the    #
  #  target host directly, not by an agent mid-session. Before this host  #
  #  evaluates/builds, author modules/hosts/nixos/pigate/secrets.yaml     #
  #  (`sops modules/hosts/nixos/pigate/secrets.yaml`) with:               #
  #  immich_kiosk_basic_auth, nginx_basic_auth.                           #
  #                                                                        #
  #  gandi_dns_pat is NOT a pigate-local secret: this host reuses the     #
  #  existing shared modules/shared/secrets.yaml gandi_dns_pat (same      #
  #  token ddclient and nixnuc's direct-ACME certs already use), picked   #
  #  up automatically from lets-encrypt.nix's own sops.secrets            #
  #  declaration - no override needed here. Gandi's PAT permission model  #
  #  can't scope narrower than whole-domain DNS write for what lego's     #
  #  gandiv5 provider currently calls (confirmed against its source:      #
  #  PUT /v5/livedns/domains/{domain}/records/{name}/TXT), so a separate  #
  #  token for pigate wouldn't actually reduce the permission surface     #
  #  today. Gandi does have a purpose-built, more narrowly-scoped         #
  #  "ownership verification record" endpoint for exactly this ACME DNS-  #
  #  01 use case, and lego gained support for it in go-acme/lego#3391     #
  #  (merged 2026-11-18, targeting the v5.7 release) - too recent to be   #
  #  in lego 5.6.0, which nixpkgs 26.11 vendors. Revisit minting a        #
  #  separate, narrowly-scoped pigate token once nixpkgs picks up         #
  #  lego 5.7+ (tracked on agents-beads-collaboration-g4f).               #
  #                                                                        #
  ##########################################################################
  sops = {
    # Matches every other host's convention. Confirmed live (first
    # install, 2026-11-23) that sops-install-secrets treats a configured-
    # but-missing keyFile as fatal even when the sshKeyPaths fallback
    # (modules/hosts/nixos/default.nix) already succeeded at importing a
    # valid identity - both setupSecrets and setupSecretsForUsers failed
    # activation as a result, because this path was never actually seeded
    # via --extra-files on that attempt. Must be seeded (same derived
    # private key used to author pigate/secrets.yaml) for activation to
    # succeed, same as every other host apparently already has in place.
    age.keyFile = "${config.users.users.${username}.home}/.config/sops/age/keys.txt";
    defaultSopsFile = ./secrets.yaml;
    secrets = {
      immich_kiosk_basic_auth = {
        owner = config.users.users.nginx.name;
        restartUnits = [ "nginx.service" ];
      };
      # Matches nixnuc/bigboy's own declaration exactly - genebean
      # tooling expects this at login (confirmed live: "~/.private-env is
      # missing" errored at console login before this was added). Content
      # was already pre-provisioned in pigate/secrets.yaml.
      local_private_env = {
        owner = "${username}";
        path = "${config.users.users.${username}.home}/.private-env";
      };
      logshipper_nginx_basic_auth = {
        owner = config.users.users.nginx.name;
        restartUnits = [ "nginx.service" ];
        sopsFile = ../../../shared/secrets.yaml;
      };
      nginx_basic_auth = {
        owner = config.users.users.nginx.name;
        restartUnits = [ "nginx.service" ];
      };
      # neededForUsers: hashedPasswordFile consumers need this decrypted
      # during the early user-setup phase of activation (a separate,
      # earlier path than sops-nix's normal /run/secrets/), not the usual
      # systemd-service activation step.
      user_password_hash.neededForUsers = true;
      # Shared fleet-wide secret (kiosk-entryway/monitoring.nix uses the
      # same one) - pigate is a recipient of this file once onboarded, no
      # new secret content needed.
      vmagent_push_pw = {
        owner = "vmagent";
        restartUnits = [ "vmagent.service" ];
        sopsFile = ../../../shared/secrets.yaml;
      };
    };
  };

  users = {
    # Brand-new host: not yet known to private-flake's per-host wiring
    # (see the ssh-keys module every host imports via
    # lib/mkNixosHost.nix), so the base account needs an explicit
    # declaration here rather than relying on that to supply it, unlike
    # the fleet's existing hosts.
    users.${username} = {
      isNormalUser = true;
      description = "Gene Liverman";
      extraGroups = [ "wheel" ];
      # Enforced on every activation (unlike initialHashedPassword/
      # initialPassword, which only apply once on first account creation
      # and never correct local drift afterward) - no other fleet host
      # does this, since they rely purely on SSH-key auth
      # (private-flake's ssh-keys.nix) with no login password at all.
      # pigate gets one anyway: physical console access matters more for
      # a DMZ bastion with no VPN fallback (see the plan's break-glass
      # access note), so the console password shouldn't be able to drift
      # from what's declared here.
      hashedPasswordFile = config.sops.secrets.user_password_hash.path;
    };

    # services.vmagent doesn't create its own service user - matches
    # kiosk-entryway/monitoring.nix's declaration exactly.
    users.vmagent = {
      isSystemUser = true;
      group = "vmagent";
    };
    groups.vmagent = { };
  };
}
