{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Single source of truth for both values systemd's per-exec chown/chmod
  # needs to agree with auditd.conf's log_group on (see the auditd service
  # block below) - previously duplicated as bare string literals in three
  # places plus a fourth copy in crowdsec.nix, with nothing to catch drift
  # if one changed without the others (confirmed by /code-review).
  # crowdsec.nix reads the group back via config.security.auditd.settings.
  # log_group directly rather than a fifth copy of the literal.
  auditLogGroup = "audit-log";
  auditLogDirMode = "0750";
in
{

  ##########################################################################
  #                                                                        #
  #  Linux audit framework: a tamper-evident record of what actually      #
  #  happened on this host (who read/wrote identity files, who ran sudo/  #
  #  su), as the forensic complement to fail2ban/CrowdSec's "stop it      #
  #  before it lands" layer - this one answers "it landed anyway, what    #
  #  did they touch". Deliberately kept to a low-noise baseline (CIS-     #
  #  benchmark-style identity/privilege watches) rather than broad exec   #
  #  tracing, which would flood the log with every root-owned systemd     #
  #  service's normal activity.                                          #
  #                                                                        #
  #  Logs are LOCAL ONLY for now - an attacker with root can wipe them -  #
  #  until the planned star1 observability stack (Tempo/Loki) exists to   #
  #  ship them off-host. Tracked in agents-beads-collaboration-g4f.       #
  #                                                                        #
  ##########################################################################

  security = {
    audit = {
      enable = true;
      rules = [
        # Identity and privilege files
        "-w /etc/passwd -p wa -k genebean-identity"
        "-w /etc/shadow -p wa -k genebean-identity"
        "-w /etc/group -p wa -k genebean-identity"
        "-w /etc/gshadow -p wa -k genebean-identity"
        "-w /etc/sudoers -p wa -k genebean-identity"
        "-w /etc/sudoers.d -p wa -k genebean-identity"

        # SSH daemon config changes
        "-w /etc/ssh/sshd_config -p wa -k genebean-sshd"

        # sudo/su invocation (scoped to the two binaries via -F exe=, not a
        # blanket euid=0 execve watch - that would log every root-owned
        # service's normal execs, not just human privilege escalation).
        #
        # Deliberately NOT "-w /run/wrappers/bin/sudo -p x" (path-watch)
        # syntax, and deliberately NOT pointed at /run/wrappers/bin/sudo
        # at all, even as a -F exe= syscall filter. Confirmed live,
        # 2026-12-03/04, with hard kernel evidence (not just theory):
        # `-F exe=` is ALSO implemented via the kernel's audit_watch
        # inode-binding mechanism on this kernel, not a pure path-string
        # comparison at syscall time as initially assumed - the audit
        # trail itself logged "op=autoremove_rule path=.../sudo
        # key=genebean-sudo" (the exact signature `-w` rules produced)
        # after a second real deploy, proving `-F exe=` is just as
        # vulnerable to inode invalidation as `-w` was. The actual
        # trigger either way is suid-sgid-wrappers.service recreating
        # /run/wrappers/bin/{sudo,su} with a new inode on every single
        # deploy/activation, regardless of whether audit-rules-nixos
        # itself restarts.
        #
        # The fix is to stop pointing at the thing that gets recreated,
        # not to find a syntax immune to inode-binding (there may not be
        # one). /run/wrappers/bin/sudo is a thin setuid wrapper NixOS
        # regenerates every activation; its entire job is to immediately
        # execve() the REAL binary at a stable /nix/store/... path
        # (confirmed by extracting the embedded target path from the
        # live wrapper binary) - that path only changes when the
        # sudo/shadow package itself is updated, not on every deploy, so
        # its inode doesn't get invalidated by routine activations.
        # config.security.wrappers.*.source is read back directly rather
        # than reconstructing "${pkgs.sudo}/bin/sudo" independently, so
        # this always matches whatever the live wrapper actually execs
        # even if that option is ever overridden to a different package.
        #
        # `-F arch=b64` is a generic alias auditctl resolves to the host's
        # own native arch at rule-load time (AUDIT_ARCH_AARCH64 on
        # hetznix02, not just x86_64) - safe here since execve is a real,
        # non-renamed syscall on every arch this flake targets, unlike
        # e.g. "open" which only exists as "openat" on aarch64.
        "-a always,exit -F arch=b64 -S execve -F exe=${config.security.wrappers.sudo.source} -F key=genebean-sudo"
        "-a always,exit -F arch=b64 -S execve -F exe=${config.security.wrappers.su.source} -F key=genebean-sudo"
      ];
    };

    auditd = {
      enable = true;

      # Dedicated group (not reusing crowdsec's own group directly) so
      # this stays about "who may read the audit trail" rather than being
      # tied to one specific consumer - auditd itself chgrps/chmods both
      # the log directory and audit.log to this group at startup once
      # log_group is set (confirmed live: /var/log/audit was 0700
      # root:root before this, which blocks even group-readable files
      # inside it from being opened by a non-root process at all).
      # crowdsec.nix adds itself to this group conditionally, same
      # pattern as its nginx-group fix.
      settings.log_group = auditLogGroup;
    };
  };

  systemd.services = {
    # NOTE: audit-rules-nixos.service previously had an after/wants/
    # ExecStartPre wait-loop on suid-sgid-wrappers.service here, added to
    # fix the genebean-sudo rules silently failing to load (`auditctl -l`
    # only showing 7 of 9 rules) because `-w` path-watches need the target
    # file to exist at rule-add time. That fix only covered this unit's
    # own startup race - the rules kept vanishing anyway on later deploys,
    # since suid-sgid-wrappers.service recreates the wrapper binaries
    # (new inode each time) independently of this unit restarting, and a
    # `-w` watch is bound to the old inode. Removed now that the rules
    # themselves (above) use `-F exe=` syscall filtering instead, which
    # has no file-existence or inode dependency at all - the root cause
    # this ordering fix was working around no longer applies.
    auditd = {
      # Confirmed live, 2026-12-03: changing security.auditd.settings
      # (e.g. the log_group fix above) never took effect on an
      # already-running auditd - the unit sets RefuseManualStop=yes (a
      # deliberate hardening default, confirmed live: `systemctl restart
      # auditd.service` is refused outright) and defines no ExecReload at
      # all, so NixOS's activation script has no way to apply a changed
      # auditd.conf to the live process. The only thing that worked was a
      # raw `systemctl kill -s HUP auditd.service` - auditd itself
      # supports SIGHUP to re-read auditd.conf (it's how it re-chgrp/chmod
      # the log directory to a new log_group), it just isn't wired as a
      # systemd-level reload. ExecReload below wires that signal as a
      # real `systemctl reload`, which RefuseManualStop doesn't block
      # (it only blocks start/stop, not reload) - reloadTriggers then
      # makes activation call it automatically whenever these settings
      # actually change, instead of silently doing nothing.
      #
      # Group= is required alongside this, not optional: confirmed live
      # (and traced to source - systemd's exec-invoke.c re-chowns every
      # LogsDirectory= to the unit's resolved Group= before *every* Exec*
      # command, including ExecReload, not just ExecStart; the unit has
      # no Group= of its own, so that resolves to root). auditd's own
      # SIGHUP handler (auditd-reconfigure.c) only re-chgrps the log
      # directory when it diffs log_group against the previous in-memory
      # config - with an unchanged auditd.conf, no diff, so it leaves
      # systemd's root:root reset in place. Without Group= here, every
      # reload (including the automatic one reloadTriggers fires) was
      # actively UNDOING log_group, not just failing to apply it -
      # reproduced twice. Setting Group= makes systemd's own chown agree
      # with auditd.conf's log_group instead of fighting it - self-heals
      # on both initial start and every subsequent reload. Safe with no
      # User= set (auditd still runs as root/uid 0, which bypasses group
      # permission checks entirely) - this only changes which group gets
      # applied for ownership purposes.
      #
      # Group= alone wasn't enough, confirmed live: the same per-exec
      # systemd logic also reapplies the module's own LogsDirectoryMode
      # (0700, no group bits at all) on every reload - after fixing the
      # chown, the directory stayed correctly group-owned but still mode
      # 700, so crowdsec was still locked out regardless of group
      # membership. auditd's own chmod-to-0750-ish logic only runs when
      # it detects a log_group diff (same gate as the chown above), so
      # it never corrects this either. Forcing LogsDirectoryMode to a
      # group-readable mode here makes systemd's own per-exec chmod
      # agree too, closing the loop the same way Group= did for chown.
      #
      # /code-review caught a real gap: reloadTriggers only hashed
      # security.auditd.settings, so a future change to ONLY Group=/
      # LogsDirectoryMode= (not log_group) would never trigger a reload
      # at all - exactly the scenario this session kept hitting manually
      # while developing this fix, since those two values were added in
      # later commits than log_group itself. Including both here closes
      # that gap for any future change to either.
      reloadTriggers = [
        (builtins.toJSON config.security.auditd.settings)
        auditLogGroup
        auditLogDirMode
      ];
      serviceConfig = {
        ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
        Group = auditLogGroup;
        LogsDirectoryMode = lib.mkForce auditLogDirMode;
      };
    };
  };

  users.groups.${auditLogGroup} = { };
}
