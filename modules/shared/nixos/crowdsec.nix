# CrowdSec (dry-run only) plus its firewall bouncer.
#
# nixos-26.11 ships the rewritten crowdsec module in-tree (NixOS/nixpkgs
# pull request 535319), so no import from nixpkgs-unstable is needed. The
# older release-26.05 module had three real bugs (api.server.enable
# defaulted to false, the bouncer's registerBouncer script assumed
# /etc/crowdsec/config.yaml existed, and the acquisitions option moved) and
# this file used to work around them by importing the unstable module files.
{
  config,
  lib,
  ...
}:
let
  hasNginx = config.services.nginx.enable;
  hasAuditd = config.security.auditd.enable;
in
{
  ##########################################################################
  #                                                                        #
  #  CrowdSec, DRY-RUN ONLY - do not flip this to enforcing without       #
  #  re-reading agents-beads-collaboration-g4f first.                     #
  #                                                                        #
  #  The repo owner was burned by CrowdSec years ago: it locked out       #
  #  legitimate traffic almost immediately. The most likely cause was     #
  #  the community blocklist - bans made by OTHER people's CrowdSec       #
  #  installs, pulled in automatically via the Central API. Two           #
  #  deliberate decisions below exist specifically to not repeat that,    #
  #  both now handled natively by the module's own setup script rather    #
  #  than a custom provisioning unit:                                     #
  #                                                                        #
  #    1. config.api.server.online_client.credentials_path is left at     #
  #       its default (null) - the module's setup script only runs        #
  #       `cscli capi register` when this is set, so leaving it unset     #
  #       means this install NEVER registers with the Central API and     #
  #       never pulls the community blocklist. Local scenarios (this      #
  #       host's own logs) are the only decision source.                  #
  #    2. settings.simulation.simulation = true marks every decision as   #
  #       simulated - a compliant bouncer (crowdsec-firewall-bouncer      #
  #       below) logs what it WOULD have blocked without touching the     #
  #       firewall. Fully declarative now - the module writes this        #
  #       straight to simulation.yaml, no imperative cscli step needed.   #
  #                                                                        #
  #  Collections installed are deliberately narrow (linux, sshd, nginx)   #
  #  to match what's actually running - add more only alongside whatever  #
  #  new log source needs it.                                             #
  #                                                                        #
  #  Decisions/alerts from this dry-run live only in CrowdSec's local      #
  #  SQLite DB (`cscli decisions list` / `cscli alerts list`) until the   #
  #  planned star1 observability stack (Tempo/Loki) exists to ship them   #
  #  somewhere durable. Tracked in agents-beads-collaboration-g4f.        #
  #                                                                        #
  ##########################################################################

  services.crowdsec = {
    enable = true;

    hub.collections = [
      "crowdsecurity/linux"
      "crowdsecurity/nginx"
      "crowdsecurity/sshd"
    ]
    ++ lib.optionals hasAuditd [ "crowdsecurity/auditd" ];

    settings = {
      simulation.simulation = true;

      # Explicit rather than relying on the module's own identical
      # "127.0.0.1:8080" default, so this port is registered (and so any
      # future collision on one of this module's hosts is caught by
      # reading modules/genebean/nixos/ports.nix, not by `ss` on the host).
      config.api.server.listen_uri = "127.0.0.1:${toString config.genebean.ports.crowdsec-lapi.port}";

      # Without this, crowdsec starts but reads nothing - confirmed by the
      # evaluator's own warning the first time this module was added
      # without it. Split the same way fail2ban-nginx.nix's jails had to
      # be, for the same confirmed reason: nginx's error_log defaults to
      # "stderr" (journald), while its access_log has no override and
      # falls back to the real file at /var/log/nginx/access.log.
      acquisitions = [
        {
          source = "journalctl";
          journalctl_filter = [ "_SYSTEMD_UNIT=sshd.service" ];
          labels.type = "syslog";
        }
        {
          source = "journalctl";
          journalctl_filter = [ "_SYSTEMD_UNIT=nginx.service" ];
          labels.type = "nginx";
        }
        {
          filenames = [ "/var/log/nginx/access.log" ];
          labels.type = "nginx";
        }
      ]
      ++ lib.optionals hasAuditd [
        # crowdsecurity/auditd-logs' own grok pattern needs the raw file
        # format auditd writes (`type=SYSCALL msg=audit(ts:id): ...`), not
        # journald's copy of the same events - confirmed live, 2026-12-03:
        # journald's native audit-transport capture already strips the
        # `type=`/`msg=audit(...):` wrapper into separate fields
        # (_AUDIT_TYPE_NAME, _AUDIT_ID, etc.), so a journalctl acquisition
        # here would never match this parser's filter. labels.type here
        # becomes evt.Parsed.program directly (crowdsecurity/non-syslog's
        # own fallback, since "auditd" isn't "syslog"/"unifi") - matches
        # the auditd-logs parser's own `program == 'auditd'` filter exactly.
        {
          filenames = [ "/var/log/audit/audit.log" ];
          labels.type = "auditd";
        }
      ];
    };
  };

  services.crowdsec-firewall-bouncer = {
    enable = true;
    # Safe to auto-register now: /etc/crowdsec/config.yaml genuinely exists
    # (the new module symlinks it unconditionally via tmpfiles), unlike the
    # pinned module this used to crash against.
    registerBouncer.enable = true;
  };

  # /var/log/nginx is 0750 nginx:nginx (nginx's own NixOS module) - the
  # crowdsec user (its own dedicated uid, not a member of "nginx") has no
  # access to it otherwise. Confirmed live, 2026-12-01: `sudo -u crowdsec
  # ls /var/log/nginx/` returned "Permission denied", and the acquisition
  # above's file source logged "No matching files for pattern
  # /var/log/nginx/access.log" on every start - the crowdsecurity/nginx
  # collection's actual HTTP-level parser (status codes, request paths,
  # rate-limit buckets) has never been able to read anything from this
  # file on any host, only the journalctl-based error_log source worked.
  # Same fix, same reasoning as vector's identical SupplementaryGroups fix
  # in log-shipping.nix.
  #
  # Same class of gap for auditd: /var/log/audit is 0700 root:root by
  # default, which blocks a non-root process even if a file inside it
  # were group-readable (directory traversal needs its own permission
  # bit). Deliberately NOT just adding crowdsec to root or loosening the
  # directory wholesale - auditd.nix's own log_group setting makes
  # auditd itself chgrp/chmod both the directory and audit.log to a
  # dedicated group at startup, so this only grants read access to the
  # audit trail, not write/tamper capability. Read back from auditd.nix's
  # own setting rather than a separate "audit-log" string literal here -
  # /code-review caught that this value was already duplicated across
  # three places in auditd.nix with nothing to catch drift if one changed
  # without the others; this would have been a fourth.
  #
  # /code-review also caught a real gap, confirmed by this session's own
  # live testing: changing extraGroups below only updates /etc/group via
  # activation - it does not restart the already-running crowdsec.service,
  # so the process keeps its old supplementary groups (confirmed live,
  # repeatedly, on nixnuc/hetznix01/hetznix02: `id crowdsec` showed the
  # new group immediately, but `sudo -u crowdsec ls ...` still failed
  # until an explicit `systemctl restart crowdsec`). restartTriggers
  # restarts automatically whenever this list actually changes - for
  # nginx or audit-log alike - closing that gap generally instead of
  # needing a manual restart rediscovered by hand on every host.
  systemd.services = {
    crowdsec.restartTriggers = [
      (builtins.toJSON config.users.users.crowdsec.extraGroups)
    ];

    # crowdsec-setup's first step is `cscli hub update`, which needs DNS and
    # the internet. Upstream runs it once after network-online.target with
    # no retry, but "online" is not "upstream DNS answers": on pigate's
    # first 26.11 boot the gateway's resolver (192.168.23.1) ignored
    # queries for ~20 s after the link came up, the lookup failed and the
    # unit stayed failed until rerun by hand. hetznix01 hit the same
    # failure from a different cause (its own resolver starting late; see
    # its nss-lookup.target ordering). Retrying covers both. 20 s apart and
    # at most 5 starts in 5 minutes: about a minute and a half of retries,
    # then it gives up and stays failed, so a real hub outage still shows
    # up as a failed unit instead of retrying forever.
    crowdsec-setup = {
      serviceConfig = {
        Restart = "on-failure";
        RestartSec = "20s";
      };
      startLimitBurst = 5;
      startLimitIntervalSec = 300;
    };
  };

  users.users.crowdsec.extraGroups =
    lib.optionals hasNginx [ "nginx" ]
    ++ lib.optionals hasAuditd [ config.security.auditd.settings.log_group ];
}
