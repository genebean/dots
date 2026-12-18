# Immich: Docker Compose -> NixOS container cutover (one-time, manual)

Referenced from `containers/immich.nix` and `containers/immich-kiosk.nix`.
Moves Immich and Immich Kiosk off the unmanaged compose stacks in
`~/compose-files/immich-app` and `~/compose-files/immich-kiosk` into two
NixOS (systemd-nspawn) containers, `immich` and `immich-kiosk`, running
nixpkgs' `services.immich` and `services.immich-kiosk`
(genebean/dots#834). Run it on nixnuc yourself, one step at a time,
checking each step's output before the next.

Both containers sit on VLAN 2332, the services VLAN pigate already
reaches nixnuc on, through a new bridge `br-apps` whose only member is
nixnuc's `vlan2332` (`containers/nspawn-network.nix`), each with its own
address (`containers/nspawn-addresses.nix`), like star1's containers.
nixnuc's own 192.168.23.130 moves from `vlan2332` onto the bridge.
Two bridge filters (`nspawn-port-filter.service`, an nftables
bridge-family table) stop the containers reaching nixnuc itself and
lock each container to its own MAC and address.
pigate's `immich` and `immich-kiosk` vhosts move from that address to
the container addresses, so this cutover deploys pigate too. The public URLs, and so the Uptime Kuma
check, don't change. Commands inside a container go through
`sudo nixos-container run <name> -- <command>` (a root login shell in the
container); these helpers save typing:
```
irun() { sudo nixos-container run immich -- "$@"; }
ipsql() { irun runuser -u postgres -- psql -d immich "$@"; }
```

## What moves and what doesn't

- **Photos** stay exactly where they are, in `/orico/immich/library` (ZFS
  dataset `orico/immich`), bind-mounted into the `immich` container at
  the same path. Nothing is copied; only the owner changes, from root
  (the compose container) to uid/gid 900 (the container's `immich` user;
  the host has no user by that number, so `ls` shows `900`).
- **Database**: logical dump from the compose stack's PostgreSQL 14
  (`ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0`,
  data dir `/orico/immich/postgres`) restored into the `immich` container's
  own PostgreSQL 18, whose data dir is the new dataset
  `orico/immich/postgresql` (mounted at `/orico/immich/postgresql`, created
  by `zfs-create-orico-datasets` on deploy). Users, albums, faces, API
  keys, shared links and the web-UI system settings all live in this
  database, so they all come across. nixnuc's shared PostgreSQL 16 is not
  touched at all. The PG 14 data dir is only read, never changed, which
  is what makes rollback simple.
- **Versions match**: the compose stack ran Immich v3.4.2 and nixos-26.11
  ships 3.4.2, so the restored schema needs no migrations. Re-check in
  step 7 (Immich refuses to start on a database migrated by a newer
  version).
- **VectorChord** goes from 0.4.3 to nixpkgs' 1.1.1 (pgvector 0.8.7), both
  inside Immich's supported ranges. The restore re-creates the
  `clip_index`/`face_index` vector indexes with the new version.
- **File paths**: the database stores absolute paths as the compose
  container saw them (`/usr/src/app/upload/...`). Immich notices the media
  location changed on its first start and rewrites them to
  `/orico/immich/library/...` itself, logging "Detected a change to media
  location".
- **pgvecto.rs** (`vectors` extension): still installed in the old
  database but unused - every embedding is a pgvector `vector` column with
  a VectorChord index. The restore leaves it out; nixpkgs no longer ships
  it.
- **Machine-learning models** are downloaded again into the container's
  `/var/cache/immich` on first use (the old ones are in the compose
  `model-cache` volume).
- **Backups**: the container dumps its database nightly at 23:00 into
  `/var/backup/immich-postgresql/immich.sql.gz` on the host (restic
  backs that directory up at 02:00). Immich's own nightly dumps keep going
  to `/orico/immich/library/backups`, as before.
- **Kiosk** has no state; its config moved into `containers/immich-kiosk.nix`.
  The two secrets from the old `config/config.yaml` (`immich_api_key` and
  `kiosk.password`) move into sops. It now talks to Immich directly at
  Immich's container address over the bridge, while its links and QR
  codes still point at the public URL.

## Before cutover day

1. Pick the container addresses and check UniFi. Needed from you (the
   TODO placeholders in `containers/nspawn-addresses.nix` and pigate's
   `nixnuc_immich_ip` / `nixnuc_immich_kiosk_ip` - both hosts refuse to
   build until they're replaced):
   - an address in 192.168.23.131-.254 for each container, `immich` and
     `immich-kiosk`, that the UDM won't hand out by DHCP on VLAN 2332
     (leave room after them for later nixnuc containers)
   - UniFi firewall rules, unless today's rules already cover the whole
     192.168.23.128/25 rather than only nixnuc's .130:
     - pigate (DMZ, 192.168.23.2) -> the `immich` address, TCP 2283
     - pigate -> the `immich-kiosk` address, TCP 3001
     - the `immich` address -> internet, HTTPS 443 (Hugging Face model
       downloads, Immich's GitHub version check), plus DNS to the UDM
       (192.168.23.129) from both container addresses
   - nothing for the kiosk reaching Immich: same VLAN, over the bridge
   - nothing on the switch: nixnuc's port already carries 2332 tagged
   - check whether anything else reaches Immich or the kiosk at
     nixnuc's own address (192.168.20.190 or .23.130) rather than the
     public URLs - e.g. Home Assistant's kiosk-entryway dashboard
     (192.168.22.22). Only pigate showed up in nixnuc's connection
     table on 2026-12-18, but that was a single snapshot. Anything that
     does must switch to the public URL, or to the container address
     plus its own UniFi rule.

2. Add the kiosk secrets on nixnuc, copying the values from
   `~/compose-files/immich-kiosk/config/config.yaml`:
   ```
   cd ~/repos/dots
   sops modules/hosts/nixos/nixnuc/secrets.yaml
   # add:  immich_kiosk_api_key: <immich_api_key value>
   #       immich_kiosk_password: <kiosk.password value>
   ```
   Commit that to the PR branch. CI's nixnuc build fails until both exist
   (sops-nix checks every declared secret is in the file).

3. Dry-activate both hosts to see the full change lists. pigate is a
   Raspberry Pi: cache its closure first, from the same checkout and
   commit:
   ```
   deploy .#nixnuc --skip-checks --dry-activate --hostname 192.168.20.190
   nix run .#cache-host -- pigate
   deploy .#pigate --skip-checks --dry-activate
   ```
   nixnuc: expect `container@immich.service` and
   `container@immich-kiosk.service`, `nspawn-port-filter.service`,
   `zfs-create-orico-datasets`, tmpfiles, lldpd, and systemd-networkd picking up the bridge (the
   192.168.23.130 address and route move from `vlan2332`'s network file
   to `br-apps`'s). No `postgresql.service` restart. pigate: nginx reload
   only.

## Cutover

4. Snapshot the dataset. This covers the photos and the PG 14 data dir
   together, at the same instant:
   ```
   sudo zfs snapshot orico/immich@pre-native-$(date +%Y%m%d)
   ```

5. Stop the Immich server and ML containers so nothing writes to the
   database, then dump it (custom format) while its database container is
   still up. `-f` inside the container rather than a pipe, so the dump
   has a complete table of contents for step 8's `-L`:
   ```
   cd ~/compose-files/immich-app
   sudo docker compose stop immich-server immich-machine-learning
   sudo docker exec immich_postgres psql -U postgres -d immich -Atc 'select count(*) from asset;'
   sudo docker exec immich_postgres pg_dump -U postgres -Fc -f /tmp/immich-pg14.dump immich
   sudo install -d -m 0700 /var/backup/immich-migration
   sudo docker cp immich_postgres:/tmp/immich-pg14.dump /var/backup/immich-migration/
   ls -la /var/backup/immich-migration/
   ```
   Note the asset count for step 9.

6. Bring both compose stacks down. `down` removes the containers (so
   their `restart: always` can't bring them back after a reboot) but
   keeps the data dirs, named volumes and compose files:
   ```
   cd ~/compose-files/immich-app && sudo docker compose down
   cd ~/compose-files/immich-kiosk && sudo docker compose down
   ```

7. Deploy with `immich-server` held back, so it can't start against the
   still-empty database. Make this temporary edit to
   `containers/immich.nix` in the working tree - do NOT commit it:
   ```nix
   config =
     { lib, pkgs, ... }:
     {
       ...
       # TEMPORARY - cutover step 7 only
       systemd.services.immich-server.wantedBy = lib.mkForce [ ];
       ...
   ```
   then:
   ```
   deploy .#nixnuc --skip-checks --hostname 192.168.20.190
   ```
   This creates the bridge, the `orico/immich/postgresql` dataset and
   both containers.

   **Creating the bridge briefly interrupts all VLAN 2332 traffic**: for
   a moment 192.168.23.130 is on neither `vlan2332` nor `br-apps`, so
   every site pigate proxies to nixnuc is down, not just Immich. SSH and
   deploy-rs use the main LAN (192.168.20.190) and aren't affected; if
   the host does drop off, deploy-rs rolls back. The bridge also has its
   own MAC address (vlan2332 used eno1's), so the UDM may take a little
   while to relearn where .130 is.

   Inside `immich`, PostgreSQL 18 initialises its cluster
   and creates the `immich` role and database with the extensions;
   redis-immich and immich-machine-learning start; immich-server stays
   stopped. The kiosk starts too (it shows errors until Immich is up).
   Check:
   ```
   networkctl status br-apps            # routable, with 192.168.23.130; not "configuring"
   ip -4 addr show vlan2332             # no address any more
   curl -sI https://id.home.technicalissues.us | head -1   # another pigate -> nixnuc site is back
   systemctl is-active nspawn-port-filter container@immich container@immich-kiosk   # all active
   sudo nft list table bridge nspawn_ports   # both containers' MAC + address lines, then the drops
   irun ip link show eth0               # link/ether 02:6e:6e:00:00:01
   irun ping -c1 -W1 192.168.23.130     # FAILS, as it should: containers can't reach nixnuc
   sudo nixos-container run immich-kiosk -- ping -c1 <immich address>   # kiosk -> Immich works
   irun ip -4 addr show eth0            # the immich address
   irun ping -c1 192.168.23.129         # reaches the UDM
   irun systemctl is-active immich-server                         # inactive
   irun systemctl cat immich-server | grep -o 'immich-[0-9.]*' | head -1   # immich-3.4.2, not older than .env's IMMICH_VERSION
   ipsql -c '\dx'   # vector, vchord, cube, earthdistance, pg_trgm, unaccent, uuid-ossp
   ```

8. Copy the dump to where the container's postgres user can read it
   (`/var/backup/immich-postgresql` on the host is `/var/backup/postgresql`
   inside), then restore it, leaving out the extension entries (step 7
   created them) and the unused `vectors` schema. `--role=immich` makes
   every restored object owned by the `immich` role; `--single-transaction`
   means a failure leaves the database empty rather than half-restored:
   ```
   sudo install -m 0600 -o 71 -g 71 /var/backup/immich-migration/immich-pg14.dump /var/backup/immich-postgresql/
   irun runuser -u postgres -- sh -c "pg_restore -l /var/backup/postgresql/immich-pg14.dump \
     | grep -v -E ' EXTENSION - | COMMENT - EXTENSION | SCHEMA - vectors ' > /tmp/restore.list"
   irun runuser -u postgres -- pg_restore --no-owner --no-privileges --role=immich \
     --single-transaction --exit-on-error \
     -L /tmp/restore.list -d immich /var/backup/postgresql/immich-pg14.dump
   ipsql -c 'ALTER DATABASE immich SET vchordrq.probes = 1;' -c 'ANALYZE;'
   ```
   (`vchordrq.probes = 1` was set on the old database; Immich keeps it in
   step with its index settings.)

9. Check the restore, then remove the copy (restic would otherwise back
   it up every night next to the real dumps):
   ```
   ipsql -Atc 'select count(*) from asset;'     # same as step 5
   ipsql -Atc 'select count(*) from "user";'
   ipsql -Atc "select indexname from pg_indexes where indexname in ('clip_index','face_index');"
   ipsql -Atc "select tableowner, count(*) from pg_tables where schemaname='public' group by 1;"   # all immich
   sudo rm /var/backup/immich-postgresql/immich-pg14.dump
   ```

10. Hand the library to the container's `immich` user and start the
   server:
   ```
   sudo chown -R 900:900 /orico/immich/library
   irun systemctl start immich-server
   irun journalctl -u immich-server -f
   ```
   Look for "Detected a change to media location, performing an
   automatic migration of file paths from /usr/src/app/upload to
   /orico/immich/library", then the server listening on 2283, and no
   folder-check errors.

11. Point pigate at the containers (cache first, as in step 3):
    ```
    nix run .#cache-host -- pigate
    deploy .#pigate --skip-checks
    ssh <pigate> curl -s http://<immich address>:2283/api/server/ping   # {"res":"pong"}
    ```
    If pigate can't reach a container while it still reaches nixnuc's
    own .130, check that the container's `eth0` has its MAC from
    `nspawn-addresses.nix` (the bridge filter drops anything else), then
    the UniFi rules from step 1, then on nixnuc `sudo iptables -S FORWARD`: Docker loads
    `br_netfilter`, so bridged container traffic also passes the host's
    FORWARD chain, whose policy must stay ACCEPT.

12. Verify:
    - `curl -s https://immich.home.technicalissues.us/api/server/ping` -> `{"res":"pong"}`
    - `curl -s https://immich.home.technicalissues.us/api/server/version` -> 3.4.2
    - `ipsql -Atc 'select "originalPath" from asset limit 1;'` starts with
      `/orico/immich/library/`
    - Web: log in at https://immich.home.technicalissues.us, open an
      album, open a full-size photo, play a video, search by text (the
      first smart search downloads the CLIP model, so it is slow once),
      upload a photo from the phone app.
    - Kiosk: open https://immich-kiosk.home.technicalissues.us/kiosk-gene-desk
      and check both wall displays.
    - Uptime Kuma (hetznix01) "Immich" monitor is green.

13. Deploy the real config (the committed branch, without the step 7
    edit), so `immich-server` is wanted at boot again:
    ```
    command git -C ~/repos/dots checkout -- modules/hosts/nixos/nixnuc/containers/immich.nix
    deploy .#nixnuc --skip-checks --hostname 192.168.20.190
    irun systemctl is-enabled immich-server   # enabled
    irun systemctl is-active immich-server    # active
    ```
    The container's definition changed, so this deploy restarts the whole
    `immich` container (a short outage) - which also proves Immich and its
    database come back on their own. Re-check the ping from step 12.

14. Optionally run the container's database backup once now instead of
    waiting for 23:00:
    ```
    irun systemctl start postgresqlBackup-immich.service
    ls -la /var/backup/immich-postgresql/
    ```

## Rollback

Until you clean up (below), going back is:
```
sudo systemctl stop container@immich container@immich-kiosk
cd ~/compose-files/immich-app && sudo docker compose up -d
cd ~/compose-files/immich-kiosk && sudo docker compose up -d
```
then redeploy `main` to pigate first (`cache-host` first, as above), so
it proxies to nixnuc's own address again, and then to nixnuc, which
removes both containers, the bridge filters and the bridge and moves
192.168.23.130 back to `vlan2332` - the same brief VLAN 2332
interruption as step 7. The compose containers run as root, so the
ownership change in step 10 doesn't matter to them. Anything uploaded while the new Immich ran is on disk but not in
the old database, so upload it again after rolling back. The new
cluster's data stays in `orico/immich/postgresql` until you destroy that
dataset (`sudo zfs destroy orico/immich/postgresql`).

If files under `/orico/immich` were damaged, roll the dataset back to the
step 4 snapshot (this also rolls back the PG 14 data dir, to the same
moment; the child `orico/immich/postgresql` dataset isn't affected):
`sudo zfs rollback orico/immich@pre-native-<date>`.

## Clean-up (only once you're happy, and only when you decide)

- `~/compose-files/immich-app` and `~/compose-files/immich-kiosk`
- `/orico/immich/postgres` (the old PG 14 data dir) and the compose
  `immich_model-cache` volume (`sudo docker volume rm immich_model-cache`)
- `/var/backup/immich-migration`
- the `orico/immich@pre-native-<date>` snapshot
