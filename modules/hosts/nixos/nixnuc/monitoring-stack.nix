{
  addresses,
  config,
  pkgs,
  ...
}:
{
  environment.systemPackages = with pkgs; [
    # Keeping empty for manual testing if needed
  ];

  services = {
    # ----------------------------
    # vmagent: scrape this host's own exporters, push out through pigate
    # ----------------------------
    # Grafana, VictoriaMetrics, and the Home Assistant/Uptime Kuma scrape
    # jobs (which have nothing to do with this host's own hardware) moved
    # to star1 (modules/hosts/nixos/star1/containers/{grafana,
    # victoriametrics}.nix) - this vmagent now only scrapes nixnuc's own
    # node/nginx/cadvisor exporters and remote-writes them out through
    # pigate, the same pattern every other fleet host already uses
    # (see star1/monitoring.nix for the identical shape).
    vmagent = {
      enable = true;
      package = pkgs.victoriametrics;

      # Prometheus-style scrape configuration
      prometheusConfig = {
        global.scrape_interval = "15s";

        scrape_configs = [
          # Node exporter: CPU, memory, disk, diskio, network, system, ZFS
          {
            job_name = "node";
            static_configs = [
              {
                targets = [
                  "127.0.0.1:${toString config.genebean.ports.node-exporter.port}" # nixnuc
                  "${addresses.byName.home-assistant}:${toString config.genebean.ports.node-exporter.port}"
                  "umbrel:${toString config.genebean.ports.node-exporter.port}"
                ];
              }
            ];
            metric_relabel_configs = [
              {
                source_labels = [
                  "__name__"
                  "nodename"
                ];
                regex = "node_uname_info;0d869efa-prometheus-node-exporter";
                target_label = "nodename";
                replacement = "homeassistant";
              }
              {
                source_labels = [ "__name__" ];
                regex = "go_.*";
                action = "drop";
              }
            ];
            relabel_configs = [
              {
                # source_labels defaults to [ ] (matches against an empty
                # string) when omitted - these two rules' regexes never
                # actually matched anything without this, so "instance"
                # silently stayed as the raw scrape address instead of
                # being rewritten (confirmed live: VictoriaMetrics had
                # instance="127.0.0.1:9100"/"192.168.22.22:9100", never
                # "nixnuc"/"homeassistant", since this was first written).
                regex = "127.0.0.1.*";
                replacement = "${config.networking.hostName}";
                source_labels = [ "__address__" ];
                target_label = "instance";
              }
              {
                # Dots escaped and the port's colon spelled out, so this
                # matches only Home Assistant's address (relabel regexes
                # are anchored at both ends), not e.g. 192.168.22.220.
                regex = "${builtins.replaceStrings [ "." ] [ "\\." ] addresses.byName.home-assistant}:.*";
                replacement = "homeassistant";
                source_labels = [ "__address__" ];
                target_label = "instance";
              }
            ];
          }

          # cAdvisor: Docker containers
          {
            job_name = "cadvisor";
            static_configs = [
              { targets = [ "127.0.0.1:${toString config.genebean.ports.cadvisor.port}" ]; }
            ];
            metric_relabel_configs = [
              {
                source_labels = [ "__name__" ];
                regex = "go_.*";
                action = "drop";
              }
            ];
            relabel_configs = [
              {
                target_label = "instance";
                replacement = "${config.networking.hostName}";
              }
            ];
          }

          # Nginx exporter
          {
            job_name = "nginx";
            static_configs = [
              { targets = [ "127.0.0.1:${toString config.genebean.ports.nginx-exporter.port}" ]; }
            ];
            metric_relabel_configs = [
              {
                source_labels = [ "__name__" ];
                regex = "go_.*";
                action = "drop";
              }
            ];
            relabel_configs = [
              {
                target_label = "instance";
                replacement = "${config.networking.hostName}";
              }
            ];
          }
        ];
      };

      # Remote write out through pigate, same fleet-standard endpoint
      # every other host uses - no longer a local loopback write, since
      # VictoriaMetrics itself now lives on star1.
      remoteWrite = {
        basicAuthUsername = "metricsshipper";
        basicAuthPasswordFile = config.sops.secrets.vmagent_push_pw.path;
        url = "https://monitoring.home.technicalissues.us/remotewrite";
      };

      extraArgs = [
        # Pass other remote write flags the module does not expose natively:
        "-remoteWrite.flushInterval=10s"
        "-remoteWrite.maxDiskUsagePerURL=1GB"

        # Prevent vmagent from failing the entire scrape if a target is down:
        "-promscrape.suppressScrapeErrors"

        # Enable some debugging info suggested by the interface on port 8429
        "-promscrape.dropOriginalLabels=false"
      ];
    };

    # ----------------------------
    # Exporters (using built-in NixOS modules)
    # ----------------------------

    # Node exporter - using the built-in module
    prometheus.exporters.node = {
      enable = true;
      listenAddress = "127.0.0.1";
      inherit (config.genebean.ports.node-exporter) port;
      enabledCollectors = [
        "zfs"
        "systemd"
      ];
      extraFlags = [
        "--collector.filesystem.mount-points-exclude=^/(sys|proc|dev|run|tmp|var/lib/docker/.+)($|/)"
        "--collector.diskstats.device-exclude=^(loop|ram|fd|sr|dm-|nvme[0-9]n[0-9]p[0-9]+_crypt)$"
      ];
    };

    # Nginx exporter - using the built-in module
    prometheus.exporters.nginx = {
      enable = true;
      listenAddress = "127.0.0.1";
      inherit (config.genebean.ports.nginx-exporter) port;
      scrapeUri = "https://127.0.0.1/server_status";
      sslVerify = false;
    };

    # cAdvisor for Docker containers
    cadvisor = {
      enable = true;
      listenAddress = "127.0.0.1";
      inherit (config.genebean.ports.cadvisor) port;
      extraOptions = [
        "--docker_only=true"
        "--housekeeping_interval=30s"
        "--disable_metrics=hugetlb"
      ];
    };
  };

  # ----------------------------
  # Users and groups for service accounts
  # ----------------------------
  users.users.vmagent = {
    isSystemUser = true;
    group = "vmagent";
  };

  users.groups.vmagent = { };

  # ----------------------------
  # SOPS secrets configuration
  # ----------------------------
  sops.secrets.vmagent_push_pw = {
    owner = "vmagent";
    restartUnits = [ "vmagent.service" ];
    sopsFile = ../../../shared/secrets.yaml;
  };
}
