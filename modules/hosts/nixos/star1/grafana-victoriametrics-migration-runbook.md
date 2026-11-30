# Grafana + VictoriaMetrics: nixnuc -> star1 migration runbook

Companion to `containers/grafana.nix`, `containers/victoriametrics.nix`,
and `containers/postgres.nix`. Beads coordination:
`agents-beads-collaboration-9e2.3`.

This is a **runbook, not a script** - run each step deliberately, in
order, checking output before moving on. Some downtime is expected and
acceptable (confirmed by the repo owner) - the window runs from step 2
through step 7.

**Status (2026-11-29): Step 1 complete and verified. Steps 2-8 (the
actual nixnuc data migration) not yet started - planned as a follow-up
PR.** All three containers (`star1-grafana`, `star1-postgres`,
`star1-victoriametrics`) are deployed, healthy, and running with
fresh/empty state on star1 right now. Getting here took real
troubleshooting beyond what this runbook originally anticipated - see
`bcachefs-subvolumes.nix` for the full story, summarized here:

- disko only creates a bcachefs subvolume at its own `format` time, never
  via a plain NixOS activation - the first real deploy attempt failed
  with "Mount process finished, but there is no mount" for all three new
  subvolumes, because they genuinely didn't exist on disk. Fixed by
  creating them by hand (nested under the already-mounted
  `subvolumes/storage`, zero downtime) and adding
  `bcachefs-subvolumes.nix`, an idempotent oneshot that creates any
  future missing ones automatically (same pattern as nixnuc's
  `zfs-datasets.nix`).
- A live `switch` deploy while the new containers started for the first
  time twice tripped `systemd-networkd-wait-online.service`'s 120s
  timeout and got rolled back by deploy-rs's magic-rollback - once
  genuinely (the mount failure above), once as collateral
  (`br-observe` was stuck in `configuring` forever because
  `IPv6AcceptRA` defaults on and this VLAN has zero IPv6 enabled at the
  UniFi level; fixed with `IPv6AcceptRA=false` on that interface, in
  `star1/default.nix`).
- `victorialogs`'s own subvolume (pre-existing, retrofitted in after
  star1's initial provisioning, not as cleanly as the three new ones)
  was migrated in place to the same nested pattern - stop the container,
  `rsync` its data out, recreate its subvolume nested under
  `subvolumes/storage`, `rsync` the data back in, update
  `disk-config.nix`. `/storage` itself is now the only subvolume on this
  host not made this way - structurally unavoidable, it's the root
  everything else nests under.

## 0. Prerequisites

- [x] **UniFi firewall rule**: allow the `br-observe` VLAN
      (192.168.23.96/27) -> pigate's DMZ IP (192.168.23.2) on 443. Needed
      for the Grafana container's OIDC calls to `id.home.technicalissues.us`
      (see `containers/grafana.nix`'s `extraHosts` comment). Verified
      working directly, not just assumed: `curl
      https://id.home.technicalissues.us/.well-known/openid-configuration`
      from inside `star1-grafana` returned `200` in ~40ms. Same shape as
      the existing nixnuc->pigate rule and the one tracked separately in
      `agents-beads-collaboration-9e2.1` for VictoriaLogs - not the same
      rule, this one's scoped to port 443 specifically.
- [x] **Secrets** - added to `modules/shared/secrets.yaml` (not star1's own
      `secrets.yaml` - star1 was already a recipient of the shared file via
      `.sops.yaml`, so no key-registry changes were needed): `grafana_oauth_client_id`,
      `grafana_oauth_client_secret`, `grafana_secret_key`,
      `home_assistant_token`, and `grafana_postgres_password` (the new
      password for Grafana's TCP/scram connection to the separate
      Postgres container - not migrated from nixnuc, which used peer
      auth with no password at all). `containers/grafana.nix`,
      `containers/postgres.nix`, and `containers/victoriametrics.nix`
      reference these via an explicit
      `sopsFile = ../../../../shared/secrets.yaml;` on each.
- [ ] **Remove the same four nixnuc-originated keys from
      `nixnuc/secrets.yaml`** - deliberately deferred to step 8, after
      the full migration is confirmed stable and there's no chance of
      needing to roll back to nixnuc's copies:
      `sops unset modules/hosts/nixos/nixnuc/secrets.yaml '["grafana_oauth_client_id"]'`
      (repeat for the other three keys).

## 1. Stand up the containers empty, verify, before migrating any data

**Done** (2026-11-29, see Status above for what it actually took) -
confirmed working right now:
- `machinectl shell star1-postgres` -> `psql -U postgres -c '\l'` shows
  the `grafana` database/role.
- `machinectl shell star1-victoriametrics` -> `curl 127.0.0.1:8428/health`
- `machinectl shell star1-grafana` -> reaches `star1-postgres` over TCP
  cleanly (confirmed via `journalctl -u container@star1-grafana`, no
  connection-refused/auth-failure loop).

pigate's changes are not deployed yet - nixnuc's copies stay live and
authoritative until step 7.

## 2. Freeze nixnuc's state (downtime begins here)

**Do not deploy nixnuc's changes from this PR before this step** (the
ones already merged, removing `services.grafana`/`services.victoriametrics`
and their `restic.backups.daily.paths` entries from
`monitoring-stack.nix`) - step 4 below depends on nixnuc still running
its pre-this-PR generation, which still has those paths in its restic
config. Deploying nixnuc's new config first would silently stop backing
up `/var/lib/grafana`/`/var/lib/victoriametrics` before this step ever
runs, undermining the data-safety story this runbook is built around.
nixnuc's `nix run .#deploy-rs -- .#nixnuc` only belongs in step 7, after
data is already safely on star1.

```sh
# on nixnuc, as root:
systemctl stop grafana.service victoriametrics.service vmagent.service
```

## 3. Dump Grafana's Postgres database

```sh
# on nixnuc, as root:
sudo -u postgres pg_dump grafana > /var/backup/postgresql/grafana-migration.sql
```

(`/var/backup/postgresql` is already a restic-covered path via nixnuc's
existing `services.postgresqlBackup`/`restic.backups.daily` wiring, so
the dump rides along with step 4's backup run for free.)

## 4. Trigger an out-of-band restic backup (don't wait for the nightly timer)

```sh
# on nixnuc:
systemctl start restic-backups-daily.service
# confirm it finished and note what it saw:
journalctl -u restic-backups-daily.service -n 50
```

This captures `/var/lib/grafana`, `/var/lib/victoriametrics`, and the
Postgres dump from step 3 (all already covered by nixnuc's own
`services.restic.backups.daily.paths`).

## 5. Restore nixnuc's data onto star1

```sh
# on star1, as root (star1 already has access to the shared B2 repo via
# genebean.services.restic):
export $(cat /run/secrets/restic_env | xargs)  # or source however restic_env is normally loaded
restic -r "$(cat /run/secrets/restic_repo)" --password-file /run/secrets/restic_password \
  restore latest --host nixnuc --path /var/lib/victoriametrics --target /storage/victoriametrics-restore
restic -r "$(cat /run/secrets/restic_repo)" --password-file /run/secrets/restic_password \
  restore latest --host nixnuc --path /var/lib/grafana --target /storage/grafana-restore
restic -r "$(cat /run/secrets/restic_repo)" --password-file /run/secrets/restic_password \
  restore latest --host nixnuc --path /var/backup/postgresql --target /storage/grafana-dump-restore

# Move the restored contents into the real bind-mounted paths, then fix
# ownership to the containers' static uids (restic preserves nixnuc's
# original - likely dynamic/ephemeral - numeric ownership, which won't
# match):
systemctl stop container@star1-victoriametrics container@star1-grafana
rsync -a /storage/victoriametrics-restore/var/lib/victoriametrics/ /storage/victoriametrics/
rsync -a /storage/grafana-restore/var/lib/grafana/ /storage/grafana/
machinectl shell star1-victoriametrics  # note the static victoriametrics uid/gid, then:
chown -R <uid>:<gid> /storage/victoriametrics
machinectl shell star1-grafana  # note the static grafana uid/gid, then:
chown -R <uid>:<gid> /storage/grafana
```

## 6. Load the Postgres dump into star1-postgres's postgresql_18

The dump currently sits at a host-side scratch path
(`/storage/grafana-dump-restore/...`), which `machinectl shell` can't see
directly (it opens a shell inside the container's own filesystem, not the
host's) - copy it in first:

```sh
# on star1's host, as root:
systemctl start container@star1-postgres
machinectl copy-to star1-postgres \
  /storage/grafana-dump-restore/var/backup/postgresql/grafana-migration.sql \
  /tmp/grafana-migration.sql
machinectl shell star1-postgres
sudo -u postgres psql grafana < /tmp/grafana-migration.sql
rm /tmp/grafana-migration.sql
exit
systemctl start container@star1-victoriametrics container@star1-grafana
```

Verify: load Grafana's own IP directly (not through pigate yet) and
confirm dashboards/datasources/orgs are present; query VictoriaMetrics
directly for historical data (`curl '192.168.23.100:8428/api/v1/query?query=up'`).

## 7. Cut over pigate and nixnuc (ends the downtime window)

```sh
nix run .#deploy-rs -- .#pigate --dry-activate
nix run .#deploy-rs -- .#pigate
nix run .#deploy-rs -- .#nixnuc --dry-activate
nix run .#deploy-rs -- .#nixnuc
```

Verify end-to-end: `https://monitoring.home.technicalissues.us/grafana/`
loads with history intact; a remote host's vmagent push still succeeds
(check Grafana's own "last write" or `vm_rows` panel); alert rules from
`grafana-files/alert-rules.yaml` still evaluate against the
`VictoriaMetrics` datasource UID.

## 8. Cleanup (after a burn-in period - not immediately)

Once star1's copies have run stable for a while, with no chance of
needing to roll back to nixnuc's copies:

```sh
# on nixnuc, as root:
rm -rf /var/lib/grafana /var/lib/victoriametrics /var/backup/postgresql/grafana-migration.sql
```

And on star1, remove the scratch restore directories from step 5
(`/storage/victoriametrics-restore`, `/storage/grafana-restore`,
`/storage/grafana-dump-restore`).

Also remove the four nixnuc-originated secrets, deferred from step 0:

```sh
sops unset modules/hosts/nixos/nixnuc/secrets.yaml '["grafana_oauth_client_id"]'
sops unset modules/hosts/nixos/nixnuc/secrets.yaml '["grafana_oauth_client_secret"]'
sops unset modules/hosts/nixos/nixnuc/secrets.yaml '["grafana_secret_key"]'
sops unset modules/hosts/nixos/nixnuc/secrets.yaml '["home_assistant_token"]'
```
