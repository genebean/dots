{
  config,
  lib,
  pkgs,
  username,
  ...
}:
let
  cfg = config.home-manager.users.${username}.genebean.kiosk-hardware;
  wpaUnit = "wpa_supplicant-${cfg.wirelessInterface}.service";

  # Restarts wpa_supplicant when it has been running a while without a
  # connection. Seen on kiosk-gene-desk (Pi 4, brcmfmac) on 2026-12-16:
  # the first association attempt at boot was rejected (ASSOC-REJECT
  # status_code=16, an association timeout) and wpa_supplicant then never
  # scanned or retried again - the kiosk sat offline until a manual
  # restart, which connected to the very same access point within
  # seconds. Whatever wedges it, a restart clears it, so this does that
  # automatically rather than leaving a headless box unreachable.
  wifiWatchdog = pkgs.writeShellApplication {
    name = "kiosk-wifi-watchdog";
    runtimeInputs = with pkgs; [
      coreutils
      systemd
    ];
    text = ''
      iface=${lib.escapeShellArg cfg.wirelessInterface}
      unit=${lib.escapeShellArg wpaUnit}
      # Give wpa_supplicant this long to connect on its own first - a
      # normal association takes well under 15 seconds.
      grace=45

      # operstate is "up" only once associated and through the 4-way
      # handshake; "down"/"dormant" otherwise.
      state=$(cat "/sys/class/net/$iface/operstate" 2>/dev/null || echo missing)
      if [ "$state" = up ]; then
        exit 0
      fi

      # Seconds since the unit last became active (0 if it is not active).
      since_us=$(systemctl show --property=ActiveEnterTimestampMonotonic --value "$unit")
      read -r uptime _ </proc/uptime
      age=$(( ''${uptime%.*} - since_us / 1000000 ))
      if [ "$since_us" -ne 0 ] && [ "$age" -lt "$grace" ]; then
        exit 0
      fi

      echo "$iface is $state and $unit has gone ''${age}s without connecting - restarting it"
      systemctl restart "$unit"
    '';
  };
in
{
  config = lib.mkIf cfg.enable {
    boot.supportedFilesystems = lib.mkForce [
      "ext4"
      "f2fs"
      "vfat"
    ]; # kiosk-gene-desk's full list - small enough to just share as-is rather than juggle per-host overrides

    # Man pages and -doc outputs nobody reads on a kiosk - disk space
    # matters more here (see modules/genebean/home/dev-tools.nix).
    documentation.enable = false;

    hardware = {
      enableRedistributableFirmware = true;
      graphics.enable = true;
    };

    networking = {
      firewall.enable = false;
      useNetworkd = true;
      wireless = {
        enable = true;
        interfaces = [ cfg.wirelessInterface ];
        secretsFile = config.sops.secrets.wifi_creds.path;
      };
    };

    sops.secrets.wifi_creds = {
      sopsFile = ../../shared/secrets.yaml; # two levels up from modules/genebean/nixos/, not three - this file lives at the nixos/ top level, not nested under programs/ or services/
      owner = "wpa_supplicant";
      restartUnits = [ "wpa_supplicant-${cfg.wirelessInterface}.service" ];
    };

    systemd = {
      services.kiosk-wifi-watchdog = {
        description = "Restart wpa_supplicant if WiFi has not connected";
        serviceConfig = {
          ExecStart = lib.getExe wifiWatchdog;
          Type = "oneshot";
        };
      };
      # First check lands about 45s after wpa_supplicant starts at boot,
      # well inside systemd-networkd-wait-online's 120s timeout, so a
      # wedged first attempt is recovered before network-online.target
      # gives up (which the kiosk browser waits on).
      timers.kiosk-wifi-watchdog = {
        timerConfig = {
          AccuracySec = "5s";
          OnBootSec = "60s";
          OnUnitActiveSec = "30s";
        };
        wantedBy = [ "timers.target" ];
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

    zramSwap = {
      enable = true;
      algorithm = "zstd";
      memoryPercent = 90;
    };
  };
}
