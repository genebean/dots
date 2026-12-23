# Grafana Tempo (trace storage), star1's third observability-VLAN
# container - same blast-radius reasoning as victorialogs.nix/
# victoriametrics.nix for its own nspawn container rather than running
# flat on the host.
#
# No consumer exists yet - MLflow (the intended primary trace source,
# per agents-beads-collaboration-9e2) isn't built. This stands up the
# storage/query side first, same order VictoriaLogs/VictoriaMetrics
# landed before anything fed them. MLflow is expected to land as a
# sibling container on this same VLAN (it's slated to join
# containers/postgres.nix's shared cluster too, per that file's and
# grafana.nix's own comments) - so unlike victorialogs/victoriametrics,
# this deliberately has NO pigate exposure: pigate's /logsink and
# /remotewrite exist because vector/vmagent run on hosts OUTSIDE this
# VLAN (nixnuc, hetznix01, hetznix02) and need a path in from the
# internet/Tailscale side. A same-VLAN MLflow container would reach
# Tempo directly by its br-observe address, same as Grafana already
# reaches VictoriaMetrics/VictoriaLogs below. Revisit this if MLflow
# ends up living somewhere else instead.
#
# OTLP/HTTP only (port 4318), not gRPC (4317) - this repo has no gRPC
# *ingestion* anywhere else (vector's VictoriaLogs sink and vmagent's
# remote-write are both plain HTTP), and MLflow's OTLP exporter
# supports HTTP just as directly as gRPC
# (OTEL_EXPORTER_OTLP_TRACES_PROTOCOL=http/protobuf). Adding a gRPC
# receiver with no concrete consumer yet is speculative; trivial to add
# later (distributor.receivers.otlp.protocols.grpc = { };) if something
# actually needs it.
#
# This is unrelated to the *query*-side gRPC the tempo-query vhost below
# passes through (Grafana's TraceQL search/metrics streaming) - that's
# traffic flowing the other direction (Grafana reading, not something
# writing traces in), multiplexed over the exact same HTTP port Tempo's
# REST API already uses rather than a separate receiver/port.
{
  addresses,
  config,
  lib,
  ...
}:
let
  # Captured by closure, same reasoning as victorialogs.nix/
  # victoriametrics.nix - containers.<name>.config is a separate module
  # tree that doesn't inherit the host's genebean.ports option.
  inherit (config.genebean.ports.tempo) port;
  otlpHttpPort = config.genebean.ports.tempo-otlp-http.port;
  # Referenced by both the interface address below and nginx's listen
  # addr - pulled out once so the two can't drift apart.
  containerAddress = addresses.byName.star1-tempo;
  victoriametricsPort = config.genebean.ports.victoriametrics.port;
in
{
  containers.star1-tempo = {
    autoStart = true;

    bindMounts = {
      "/run/secrets/tempo_nginx_basic_auth" = {
        hostPath = config.sops.secrets.tempo_nginx_basic_auth.path;
        isReadOnly = true;
      };
      # Trace blocks/WAL, off the host's small NVMe root and onto the
      # replicated bulk storage (disk-config.nix's tempo subvolume) -
      # same reasoning as victorialogs.nix's /var/lib/victorialogs.
      "/var/lib/tempo" = {
        hostPath = "/storage/tempo";
        isReadOnly = false;
      };
    };

    config =
      { lib, ... }:
      {
        imports = [ ./common.nix ];

        networking = {
          firewall.allowedTCPPorts = [
            port
            otlpHttpPort
          ];
          interfaces.eth0.ipv4.addresses = [
            {
              address = containerAddress;
              prefixLength = 27;
            }
          ];
        };

        # Fronts Tempo (bound to loopback-only below) with basic auth -
        # Tempo's own NixOS module has no auth option at all (confirmed
        # against its source), and VLAN isolation alone was already
        # judged insufficient once in this repo: victorialogs.nix's own
        # module-level basicAuthUsername/basicAuthPasswordFile exists
        # specifically because a security review flagged "reachable
        # directly over the VLAN with no auth" as a real gap. Same
        # credential (apr1-htpasswd form) gates both ports - no reason
        # to split query access from trace-ingest access, both are
        # equally sensitive once MLflow's GenAI tracing starts embedding
        # full prompt/completion content in spans.
        #
        # listen addr is containerAddress, not 0.0.0.0 like pigate's own
        # vhosts - confirmed live, 2026-12-14: with Tempo's own listeners
        # below bound to 127.0.0.1 on these SAME port numbers, a 0.0.0.0
        # nginx bind failed outright ("Address already in use"). Unlike
        # pigate (proxying to a *different host/container's* address, so
        # its 0.0.0.0:443 and that backend's own 443 never collide), this
        # is all one network namespace - a wildcard bind on a port and a
        # specific-address bind on that same port can't coexist on Linux
        # regardless of which one starts first. Binding nginx to this
        # container's own real address instead of 0.0.0.0 sidesteps the
        # conflict entirely (and is arguably more correct anyway - this
        # container only ever needs to be reached via that address).
        services.nginx = {
          enable = true;

          # Grafana's Tempo datasource reuses the tempo-query vhost's one
          # URL for both plain HTTP/1.1 REST calls (search, tag lookups,
          # trace fetch) and gRPC-framed streaming calls (TraceQL search/
          # metrics streaming) - confirmed live, 2026-12-14: Grafana's gRPC
          # client has no concept of a URL path to route by (every call's
          # :path is fixed by its proto method name), so content-type is
          # the only way to split the two at this one location. Same map,
          # same reasoning, as pigate's own copy of this (pigate/
          # default.nix) - this is a second, independent nginx process
          # (this container's own), so it needs its own copy of the map,
          # not a shared one.
          appendHttpConfig = ''
            map $http_content_type $tempo_is_grpc {
                default 0;
                "~^application/grpc" 1;
            }
          '';

          virtualHosts = {
            tempo-otlp = {
              basicAuthFile = "/run/secrets/tempo_nginx_basic_auth";
              listen = [
                {
                  addr = containerAddress;
                  port = otlpHttpPort;
                }
              ];
              locations."/".proxyPass = "http://127.0.0.1:${toString otlpHttpPort}";
            };
            # http2 + the grpc_pass/proxy_pass split below only matter for
            # this vhost - tempo-otlp above is plain HTTP POST ingestion,
            # nothing gRPC-shaped ever reaches it.
            tempo-query = {
              basicAuthFile = "/run/secrets/tempo_nginx_basic_auth";
              # Plain `http2 = true;` (the typed option) has no effect here
              # - confirmed against the nginx module's own source
              # (nixos/modules/services/web-servers/nginx/default.nix):
              # both its old- and new-syntax code paths for emitting http2
              # are gated on `ssl`/`hasSSL`, with no path to enable it for
              # a plain (non-TLS) listen at all. Confirmed live, 2026-12-14:
              # without this, pigate's grpc_pass (plain h2c to this vhost -
              # see pigate/default.nix's own comment) sent raw HTTP/2 bytes
              # to a listener nginx never actually put into HTTP/2 mode,
              # and the garbled response got misread as a single ~4.7MB
              # HTTP/2 frame on pigate's side ("upstream sent too large
              # http2 frame"). extraConfig is the only way to get the
              # literal `http2 on;` directive emitted for a non-ssl vhost.
              extraConfig = "http2 on;";
              listen = [
                {
                  inherit port;
                  addr = containerAddress;
                }
              ];
              # Plain extraConfig, not the typed locations."/".proxyPass
              # option - ordering matters (the conditional grpc_pass must
              # come before the fallback proxy_pass, since nginx falls
              # through to it only when the `if` above didn't already
              # complete the request), and the typed option would always
              # place its own proxy_pass line first, ahead of extraConfig.
              # Same backend port (not Tempo's separate internal
              # grpc_listen_port/9095, used for Tempo's own distributor-
              # to-ingester traffic, not this) for both branches -
              # stream_over_http_enabled below (services.tempo.settings)
              # is what makes Tempo itself multiplex gRPC query streaming
              # onto its one REST port in the first place.
              locations."/".extraConfig = ''
                if ($tempo_is_grpc) {
                  grpc_pass grpc://127.0.0.1:${toString port};
                }
                proxy_pass http://127.0.0.1:${toString port};

                # Generous timeouts - a TraceQL search/metrics stream can
                # legitimately stay open far longer than nginx's 60s
                # proxy/grpc defaults, since it holds the connection open
                # while results trickle in rather than returning one
                # prompt response.
                grpc_read_timeout 300s;
                grpc_send_timeout 300s;
              '';
            };
          };
        };

        services.tempo = {
          enable = true;

          settings = {
            # Loopback-only - nginx above (bound to containerAddress, not
            # 127.0.0.1 - see its own comment for why) is the only thing
            # allowed to reach these ports from the container's real
            # (VLAN-facing) address.
            distributor.receivers.otlp.protocols.http.endpoint = "127.0.0.1:${toString otlpHttpPort}";

            # RED metrics (request rate, errors, duration) derived from
            # span data, not metrics MLflow/anything else pushes directly -
            # the metrics-generator module is already running as part of
            # this single-process Tempo (confirmed live in its own startup
            # log: "msg=starting module=metrics-generator", same as
            # distributor/compactor/query-frontend), it just has nothing
            # enabled to generate yet. span-metrics covers per-span RED;
            # service-graphs covers the service-to-service call graph
            # Grafana's "Service graph"/node graph panels read (wired in
            # grafana.nix's Tempo datasource via jsonData.serviceMap).
            # Remote-written straight to VictoriaMetrics (already running,
            # same VLAN, already the target for vmagent's fleet-wide
            # remote-write) rather than queried back out of Tempo's own
            # local registry - one metrics backend, not two.
            metrics_generator.storage = {
              path = "/var/lib/tempo/generator/wal";
              remote_write = [
                {
                  url = "http://${addresses.byName.star1-victoriametrics}:${toString victoriametricsPort}/api/v1/write";
                }
              ];
            };

            overrides.defaults.metrics_generator.processors = [
              "service-graphs"
              "span-metrics"
            ];

            server = {
              http_listen_address = "127.0.0.1";
              http_listen_port = port;
            };

            # Local filesystem backend, same tier as victorialogs'/
            # victoriametrics' own local storage - no object-storage
            # backend exists in this fleet to point at instead. Both
            # paths land under /var/lib/tempo (bind-mounted above), so
            # they're covered by the same replicated bcachefs storage
            # and the same restic backup list (default.nix).
            storage.trace = {
              backend = "local";
              local.path = "/var/lib/tempo/blocks";
              wal.path = "/var/lib/tempo/wal";
            };

            # Required for Grafana's TraceQL search/metrics streaming
            # (its own troubleshooting docs: needs Tempo v2.2+/v2.7+
            # respectively, both satisfied here at 2.10.5) - without
            # this, Tempo never offers the streaming gRPC service at
            # all, regardless of what nginx/Grafana do on their end.
            # Confirmed top-level in Tempo's own config reference, not
            # nested under query_frontend (query_frontend has a related
            # but different max_grpc_streaming_packet_size setting).
            stream_over_http_enabled = true;
          };
        };

        # See victorialogs.nix's bindMounts comment for why DynamicUser
        # needs to be off for any service with an externally bind-mounted
        # StateDirectory (the module's default here is DynamicUser=true,
        # WorkingDirectory=StateDirectory="/var/lib/tempo" - confirmed
        # against its own source, nixos/modules/services/tracing/tempo.nix).
        systemd.services.tempo.serviceConfig = {
          DynamicUser = lib.mkForce false;
          Group = "tempo";
          User = "tempo";
        };

        # nginx's own uid/gid IS hardcoded upstream (confirmed against its
        # own source, nixos/modules/services/web-servers/nginx/default.nix:
        # `uid = config.ids.uids.nginx;` / `nginx.gid = config.ids.gids.nginx;`)
        # - same pattern as grafana's 196 or postgresql's 71, not the
        # victoriametrics/vmagent case where no upstream default exists at
        # all. Pinning our own number here (as first written) conflicts
        # with that hardcoded definition at eval time ("conflicting
        # definition values") - sops.secrets.tempo_nginx_basic_auth below
        # reads the existing value back dynamically instead, same as
        # grafana.nix does for its own secrets.
        users.groups.tempo = { };
        users.users.tempo = {
          group = "tempo";
          isSystemUser = true;
        };
      };

    hostBridge = "br-observe";
    privateNetwork = true;
    # common.nix runs inside the container's own module tree, which
    # doesn't see the host's module args; this hands it `addresses`.
    specialArgs = { inherit addresses; };
  };

  # Decrypted on the host, bind-mounted in above - this container has no
  # sops-nix of its own (same pattern as victorialogs.nix/grafana.nix).
  # Plain uid/gid, not owner/group - the host has no "nginx" user of its
  # own with this exact uid guaranteed, and sops-install-secrets resolves
  # owner/group by NAME on the HOST via a plain NSS lookup with no
  # numeric fallback (see grafana.nix's identical comment for the first
  # time this was confirmed live).
  #
  # config.ids.uids.nginx/config.ids.gids.nginx, not
  # config.containers.star1-tempo.config.users.users.nginx.uid - nginx's
  # module pulls its uid/gid from this single static registry
  # (nixos/modules/misc/ids.nix), not a literal in its own module file,
  # and that registry is merged into every config tree (host and every
  # container alike, regardless of whether nginx is even enabled there) -
  # so it's reachable directly from this host-level scope, no need to
  # dig into the container's own evaluated config at all.
  sops.secrets.tempo_nginx_basic_auth = {
    gid = config.ids.gids.nginx;
    restartUnits = [ "container@star1-tempo.service" ];
    sopsFile = ../../../../shared/secrets.yaml;
    uid = config.ids.uids.nginx;
  };
}
