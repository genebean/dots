# Immich Kiosk (slideshow for the wall displays) in its own NixOS
# systemd-nspawn container, running nixpkgs' native module. It replaced
# the unmanaged Docker Compose stack in ~/compose-files/immich-kiosk
# (genebean/dots#834); see ../immich-cutover.md.
#
# A container of its own rather than a second service in Immich's
# (immich.nix): it is a separate app with its own release cadence and
# secrets, and it talks to Immich only over Immich's API, like any other
# client. Kept apart, a kiosk upgrade or a secret rotation restarts only
# this container, not Immich and its database.
#
# Networking: its own address on VLAN 2332 through the br-apps bridge,
# like immich.nix. pigate proxies immich-kiosk.<home_domain> to it on port
# 3001. It reaches Immich directly at Immich's address on the same VLAN
# (immich_url below) - plain L2 over the bridge, so no UniFi rule, and no
# trip out to the public URL, whose hairpin NAT through the UniFi is
# unreliable for on-prem callers (see the extraHosts comments in
# nixnuc's default.nix). It needs nothing else outbound.
{ config, ... }:
let
  addrs = import ./nspawn-addresses.nix;
  inherit (config.genebean.ports.immich-kiosk) port;
  # Host-side sops secret -> where it appears inside the container.
  secretPath = name: "/run/secrets/${name}";
in
{
  containers.immich-kiosk = {
    autoStart = true;

    # Created by the owner on nixnuc, with the same values the compose
    # stack's config.yaml held. The host's root:root 0400 default is fine
    # here, unlike star1's container secrets: the module hands them to
    # the kiosk's DynamicUser through systemd's LoadCredential, which the
    # container's PID 1 reads as root, and these containers don't remap
    # uids.
    bindMounts = {
      ${secretPath "immich_kiosk_api_key"} = {
        hostPath = config.sops.secrets.immich_kiosk_api_key.path;
        isReadOnly = true;
      };
      ${secretPath "immich_kiosk_password"} = {
        hostPath = config.sops.secrets.immich_kiosk_password.path;
        isReadOnly = true;
      };
    };

    config =
      { pkgs, ... }:
      {
        imports = [ ./nspawn-common.nix ];

        networking = {
          firewall.allowedTCPPorts = [ port ];
          interfaces.eth0 = {
            ipv4.addresses = [
              {
                address = addrs.addresses.immich-kiosk;
                inherit (addrs) prefixLength;
              }
            ];
            # nixnuc's bridge filter only passes frames from this MAC
            # (nspawn-network.nix).
            macAddress = addrs.macAddresses.immich-kiosk;
          };
        };

        services.immich-kiosk = {
          enable = true;
          # Override, not nixpkgs' 0.44.2: the compose stack already ran
          # 0.45.1 and 0.44.2 predates the more_info: config layout used
          # below. Remove this override once nixpkgs' release-26.11 has
          # 0.48.1 or newer (Beads agents-beads-collaboration-bsf tracks the
          # nixpkgs bump PR). src, vendorHash and npmDeps all change
          # together with the version; buildGoModule reads vendorHash
          # through finalAttrs, so overrideAttrs is enough for it.
          package = pkgs.immich-kiosk.overrideAttrs (
            finalAttrs: _: {
              version = "0.48.1";
              src = pkgs.fetchFromGitHub {
                owner = "damongolding";
                repo = "immich-kiosk";
                tag = "v${finalAttrs.version}";
                hash = "sha256-0xaXD2R7aG27bR/iSwVCZNh6czAx0I+4NMEaSqKyHr8=";
              };
              vendorHash = "sha256-BvPHB5qcwIsG/i4UIpgzchxk59rRU8sJNIv/EGlpRas=";
              npmDeps = pkgs.fetchNpmDeps {
                inherit (finalAttrs) src;
                sourceRoot = "${finalAttrs.src.name}/frontend";
                hash = "sha256-nCb0nkTxQbD2ciwEvHHH0eWole8tkOO9825f++oHUoU=";
              };
              # Upstream's ldflags bake in the version via `rec`, so they
              # would still say 0.44.2 without this.
              ldflags = [
                "-s"
                "-w"
                "-X main.version=${finalAttrs.version}"
              ];
            }
          );
          # Ported from the compose stack's config/config.yaml. The module
          # writes this as JSON (valid YAML) to /run/immich-kiosk/config.yaml
          # at start-up, swapping each `_secret` for the file's contents.
          # Keys are alphabetical here; order doesn't matter to the kiosk.
          settings = {
            album_order = "random";
            # "ALBUM_ID", "PERSON_ID" and "country to hide" are placeholders
            # left over from upstream's sample config, kept so the bare URL
            # behaves exactly as it did under compose. Every display goes
            # through one of the redirects below, which name a real album.
            albums = [ "ALBUM_ID" ];
            background_blur = true;
            background_blur_amount = 10;
            clock_source = "client";
            cross_fade_transition_duration = 1;
            date_format = "MM/DD/YYYY";
            disable_screensaver = true;
            disable_ui = false;
            duration = 60;
            fade_transition_duration = 1;
            font_size = 100;
            frameless = false;
            hide_countries = [ "country to hide" ];
            hide_cursor = false;
            image_date_format = "YYYY-MM-DD";
            image_effect = "none";
            image_effect_amount = 120;
            image_fit = "contain";
            image_time_format = 24;
            immich_api_key._secret = secretPath "immich_kiosk_api_key";
            # What the kiosk's "open in Immich" links and QR codes point
            # at - the viewer's browser or phone, not the kiosk, follows
            # them - instead of immich_url below.
            immich_external_url = "https://immich.home.technicalissues.us";
            immich_url = "http://${addrs.addresses.immich}:${toString config.genebean.ports.immich.port}";
            kiosk = {
              inherit port;
              asset_weighting = true;
              behind_proxy = true;
              cache = true;
              fetched_assets_size = 1000;
              http_timeout = 20;
              password._secret = secretPath "immich_kiosk_password";
              prefetch = true;
              watch_config = false;
            };
            layout = "single";
            memories = false;
            more_info = {
              display = true;
              hide_button_action = "tag";
              like_button_action = "favorite";
              show = {
                asset_link = true;
                hide_button = true;
                like_button = true;
                qr_code = true;
                rating = false;
              };
            };
            optimize_images = true;
            people = [ "PERSON_ID" ];
            # Top-level since kiosk 0.48 (kiosk.redirects is deprecated).
            # The entryway albums rotate with the seasons - swap the album
            # id in both kiosk-entryway entries:
            #   Regular 797511d2-42ea-4bfc-b128-ec44c951f643
            #   Fall    20e77070-e533-433a-9e00-41b69afc135a
            #   Spring  c98304b4-1c2b-455e-9451-e6159a8249b9 (current)
            redirects.items = [
              {
                name = "kiosk-entryway";
                url = "/?album=c98304b4-1c2b-455e-9451-e6159a8249b9&show_time=false&show_date=false&transition=cross-fade&duration=3600";
                type = "internal";
              }
              {
                name = "kiosk-entryway-dashboard";
                url = "/image?album=c98304b4-1c2b-455e-9451-e6159a8249b9";
                type = "external";
              }
              {
                name = "kiosk-gene-desk";
                url = "/?album=e2281831-ae1b-45a5-8fe1-0a267ba5e1a9&show_time=false&show_date=false&transition=cross-fade&duration=300";
                type = "internal";
              }
            ];
            require_all_people = false;
            show_album_name = false;
            show_archived = false;
            show_date = true;
            show_image_date = false;
            show_image_description = false;
            show_image_exif = false;
            show_image_id = false;
            show_image_location = false;
            show_image_time = false;
            show_owner = false;
            show_person_age = false;
            show_person_name = false;
            show_progress_bar = false;
            show_time = true;
            show_videos = false;
            sleep_icon = true;
            theme = "fade";
            time_format = 12;
            transition = "none";
            use_gpu = true;
            use_original_image = false;
          };
        };

        # Same time zone as the host, for the kiosk's own logs and dates.
        time = { inherit (config.time) timeZone; };
      };

    hostBridge = addrs.bridge;
    privateNetwork = true;
  };

  # A bind-mounted secret only picks up new contents when the container
  # restarts, so a changed value restarts the whole container.
  sops.secrets = {
    immich_kiosk_api_key.restartUnits = [ "container@immich-kiosk.service" ];
    immich_kiosk_password.restartUnits = [ "container@immich-kiosk.service" ];
  };
}
