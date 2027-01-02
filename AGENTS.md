# AGENTS.md — dots

This is the authoritative agent guide for this repository. It is self-contained
— do not assume any parent or global AGENTS.md is available. For a human-readable
overview of the repo's purpose and layout, see `README.md`. This file covers what
agents need to know that the README does not.

---

## Who You're Working With

The owner is an experienced infrastructure engineer (SRE) who manages Linux
fleets, runs a NixOS homelab, and is comfortable in a terminal. He is **not an
application developer**. When working on application code:

- Comment generously — future maintenance may be done by an agent without full
  context, or by the owner returning to code he didn't write
- Prefer explicit over implicit — avoid patterns that require deep framework
  knowledge to maintain
- Prefer simple over clever — the best solution is the one that's easiest to
  understand six months later
- If something is non-obvious, explain it in a comment at the point of use

---

## What This Repo Is

A multi-system Nix flake that fully manages NixOS hosts, macOS hosts (via
nix-darwin), and home-manager-only Linux machines. Sensitive configuration lives
in a companion **private-flake** at `~/repos/private-flake` — never commit
secrets or private config here.

---

## Infrastructure Preferences

When making architectural or configuration decisions:

- **Self-hosted over cloud** — prefer infrastructure the owner controls over
  third-party SaaS or cloud services
- **Open-source over proprietary** — all else being equal, prefer open-source
- **Self-sovereign data** — avoid patterns where the owner's data is in third-party
  custody unless there is no self-hosted alternative
- **Simple over clever** — the least complex solution that meets the requirements

These are preferences, not absolute rules. External services are fine for
read-only lookups or when self-hosting is genuinely impractical.

---

## Repo Layout (agent-relevant summary)

```
flake.nix                    — inputs, outputs, host wiring
lib/                         — mkNixosHost / mkDarwinHost / mkHomeConfig helpers
modules/
  genebean/                  — reusable namespaced modules (see genebean Module Pattern below)
    home/                    — home-manager modules; options live under genebean.*
    darwin/                  — nix-darwin companion modules (e.g. Homebrew cask wiring)
  hosts/                     - host-specific modules
    nixos/<hostname>/        — per-host NixOS config + hardware + secrets.yaml
    darwin/<hostname>/       — per-host nix-darwin config
    home-manager-only/       — config for hosts running Home Manager only
  shared/                    - reusable modules
    nixos/                   — NixOS modules imported by multiple hosts
    home/general/            — Home Manager defaults for all systems and config for all GUI systems
    home/linux/              — Home Manager config for Linux-specific apps (NixOS and Home Manager only such as Ubuntu)
    files/                   — raw config files managed via xdg.configFile etc.
.claude/skills/              — project-specific Claude Code skills (committed)
```

A host's own directory (`modules/hosts/nixos/<hostname>/`, `darwin/<hostname>/`) is private to
that host - never import a file from a *different* host's directory (e.g. one host's `default.nix`
reaching into `../other-host/ports.nix`). Cross-importing like this couples hosts in a way that's
easy to lose track of - a value one host depends on can change or disappear because of an edit
made while looking only at the other host. When two hosts need the same value: promote it to a
shared location (`modules/genebean/nixos/ports.nix` for ports, `modules/shared/nixos/` for modules)
if it's genuinely fleet-wide, or declare it independently (duplicated) in each host's own file if
it isn't. See Port Registry below for the concrete port-number case.

---

## Host Inventory

| Hostname | Type | Arch | Notes |
|---|---|---|---|
| bigboy | NixOS | x86_64 | ThinkPad P52, daily driver |
| nixnuc | NixOS | x86_64 | Home server, runs most services |
| tcan-left | NixOS | x86_64 | MacPro6,1 ("trashcan"), home server, bcachefs root (3-subvolume split: `/`, `/nix`, `/var/lib`) |
| hetznix01 | NixOS | x86_64 | Hetzner VPS, runs email + matrix, primary VPS |
| hetznix02 | NixOS | aarch64 | Hetzner VPS, build host for Raspberry Pi's |
| kiosk-entryway | NixOS | x86_64 | Lenovo Q190, headless kiosk, WiFi only (`wlp3s0`) |
| kiosk-gene-desk | NixOS | aarch64 | Raspberry Pi 4, headless kiosk, WiFi only (`wlan0`) |
| pigate | NixOS | aarch64 | Raspberry Pi 4 on an SD card, DMZ gateway (nginx reverse proxy), no Tailscale (deploy node targets its static IP) |
| mightymac | macOS | aarch64 | nix-darwin managed |
| rainbow-planet | home-manager only | x86_64 | Ubuntu, old NixOS config currently commented out in flake |

---

## Build and Deploy Commands

The `nixup` and `nixdiff` aliases abstract away the differences between NixOS,
nix-darwin, and home-manager-only hosts — use them everywhere rather than
invoking the underlying tools directly. Their definitions live in:
- NixOS / home-manager-only Linux: `modules/shared/home/linux/default.nix`
- macOS (nix-darwin): `modules/hosts/darwin/home.nix`

### Check what will change before deploying

```bash
nixdiff   # builds the new config and diffs it against the currently running system
```

### Apply locally

```bash
nixup   # NixOS:            sudo nixos-rebuild switch --flake ~/repos/dots
        # nix-darwin:       darwin-rebuild switch --flake ~/repos/dots
        # home-manager only: home-manager switch --flake ~/repos/dots#gene-x86_64-linux
```

There is also `nixboot` on NixOS hosts to stage a change for the next reboot
without switching immediately.

### Deploy to a remote host

Preferred: [deploy-rs](https://github.com/serokell/deploy-rs), which handles
build/copy/activate and automatically rolls back if the new generation breaks
SSH connectivity. See the [Deploying](README.md#deploying) section of
`README.md` for full details, usage, and scope.

```bash
deploy .#<hostname>                # build, copy, activate, confirm
deploy .#<hostname> --dry-activate # preview without switching
deploy .#<hostname> --skip-checks  # required when running from mightymac (see README)
```

The SSH target is the host's LAN address from
`modules/genebean/data/addresses.nix`, or `<hostname>.technicalissues.us` for
hosts off the LAN - never Tailscale, so a deploy that restarts tailscaled
doesn't cut its own session. `--hostname <target>` overrides it for one run.
The LAN addresses assume you deploy from the LAN: off-site they're reached
through nixnuc's Tailscale subnet route, so deploying nixnuc itself from
off-site still risks cutting its own session.

**Low-power hosts (`pigate`, `kiosk-gene-desk`, `kiosk-entryway`): always run
`cache-host` before deploying, `--dry-activate` included.** deploy-rs does
remote builds for them like every node (`remoteBuild = true`), so anything
Attic lacks would actually be built on the host - the two Raspberry Pis run
from SD cards with no build host, and kiosk-entryway is a Celeron 887 on slow
WiFi. Caching first means the host only downloads. A handful of tiny
derivations (unit files, `/etc` entries) are always built on the host - Nix
never downloads those - so seeing those build is normal.

`nix run .#cache-host -- <hostname>` builds the deploy closure (on hetznix02
for the aarch64 Pis), pushes it to Attic and confirms Attic has it; only after
it prints "Done" run `deploy`. Run both from the same checkout at the same
commit - the store path covers every tracked file, so any change in between
(even uncommitted) means re-running `cache-host`. `--check` is the read-only
"is it cached?" form. If a deploy to one of these hosts is found building
real packages on the target, stop it and run `cache-host` first. See
README.md's "Pre-seeding the Attic cache" section.

`deploy` is nixpkgs' (cached) deploy-rs, installed on mightymac and the
home-manager-only hosts. Elsewhere use `nix run .#deploy-rs -- .#<hostname>`,
which is the same binary. Do not switch deploy-rs back to the flake input's
own package: it is in no binary cache and compiles from source on the
workstation and on the target (see `lib/mkDeployNode.nix`).

For hosts/scenarios outside deploy-rs's scope, or as a manual fallback,
`nixos-rebuild` can also be invoked directly - available natively on NixOS
hosts but not on home-manager-only or nix-darwin hosts, where it needs to be
brought in via `nix shell`:

```bash
nix shell nixpkgs#nixos-rebuild -c nixos-rebuild switch \
  --flake .#<hostname> \
  --target-host ssh://<ip-or-hostname> \
  --sudo
```

To only build the closure without activating (useful for checking before committing):

```bash
nix build .#nixosConfigurations.<hostname>.config.system.build.toplevel
```

### Build Raspberry Pi installer image (bootstrap media for nixos-anywhere)

Stale as of this edit: there is no `kiosk-gene-desk-sdImage` package attribute
anymore. The current approach is a generic RPi4 installer image, flashed once
and used to `nixos-anywhere` the real per-host config onto the target - not a
per-host image build. See README.md's "Host Bootstrapping" section for the
full procedure.

```bash
nix build .#rpi4-installer
```

---

## Secrets Management

All secrets use **sops-nix**. Encrypted `secrets.yaml` files live per-host under
`modules/hosts/nixos/<hostname>/` and shared secrets at `modules/shared/secrets.yaml`.

- Age key derivation: `ssh-to-age -private-key -i ~/.ssh/id_ed25519 > ~/.config/sops/age/keys.txt`
- Key registration: `.sops.yaml` at repo root controls which age keys decrypt which files
- Edit a secret: `sops modules/hosts/nixos/<hostname>/secrets.yaml`

When a secret must be readable by a non-root service user, set `owner` on the
`sops.secrets` entry (e.g. `owner = "wpa_supplicant"` for wifi credentials).
The default is `root:root 0400`.

**Secrets bind-mounted into nspawn containers are different - `owner`/`group`
cannot work at all.** sops-install-secrets resolves `owner`/`group` by name on
the host via a plain NSS lookup (confirmed in its own source,
`pkgs/sops-install-secrets/main.go`'s `validateOwner` calling `user.Lookup`
unconditionally) - and the host has no "grafana"/"vmagent"/whatever user, only
the container does. `owner = "grafana"` fails activation outright ("unknown
user"). Use numeric `uid`/`gid` instead, which chown by number directly and
don't require the name to exist on the host - but pin that number explicitly
(`users.users.<name>.uid = <n>;` inside the container's own config) rather
than trusting `isSystemUser`'s auto-allocation: that allocation isn't
guaranteed stable across rebuilds, and worse, once a system user is first
created inside a container, NixOS won't force-reassign its uid on a later
config change or even a full container restart (confirmed live, 2026-11-29 -
a declared `uid = 999;` silently never took effect on an already-existing
user). If an upstream NixOS module already hardcodes a fixed uid for its own
service user (e.g. `postgresql` = 71, `grafana` = 196, `nginx` = 60), don't
fight it with your own override (causes a hard eval conflict).

Check `nixos/modules/misc/ids.nix` (upstream nixpkgs) first - most of these
"hardcoded" values are actually the module reading `config.ids.uids.<name>`/
`config.ids.gids.<name>`, a single static registry merged into *every* config
tree (host and every container alike, regardless of whether that service is
even enabled there), not a literal baked into the service's own module file.
When that's the case, reference `config.ids.uids.<name>`/`config.ids.gids.<name>`
directly from the host's own top-level scope - simpler than digging into the
container's evaluated config, and it's how `containers/postgres.nix` and
(for its uid) `containers/grafana.nix` do it. This only works when the
registry actually has a live entry for that name - some entries are commented
out as unused on one side only (e.g. `grafana`'s `gid` - the uid at 196 is
live, but the matching gid line is `#grafana = 196; #unused`), meaning that
side isn't registry-backed and must still be pinned/read back the older way
below.

When there's no registry entry at all (the uid/gid is genuinely self-pinned,
not upstream-hardcoded - e.g. `victoriametrics.nix`'s `vmagent`), read it back
dynamically instead: `config.containers.<name>.config.users.users.<user>.uid`
is a readable nested option value from the host's own scope, even though the
reverse (a container reading host-level custom options) isn't. Before
picking a number to pin yourself, check it's actually free inside that
specific container's own namespace (`cat /etc/passwd`/`/etc/group` live) -
baseline accounts (`nscd`, `systemd-oom`, etc.) already occupy some of the
900s range and a Nix-level eval conflict won't catch a collision with those.

If the **same secret value** must be readable by two different containers
(e.g. a shared Postgres password, read by both the database container to set
it and the app container to authenticate with it), one host-side file can't
satisfy two different consuming uids via chown. Declare it twice under two
distinct `sops.secrets.<name>` keys, each with its own `uid`/`gid`, and set
`key = "<the real secret name>"` on both (defaults to the attrset key,
decrypts the identical underlying value from the sops file either way) -
each decrypts to its own independently-owned file on disk. Prefer this over
`sops.templates` (which exists for *composing* file content - e.g. wrapping
a value in `KEY=value` for an env file - not for this same-value-different-
owner case) and over falling back to world-readable `mode`.

---

## Private Flake

Sensitive host modules (wifi networks, email accounts, Tailscale keys, etc.) live
in `~/repos/private-flake`. It is a flake input and its modules are passed via
`additionalModules` in `flake.nix`. When diagnosing a host issue, always check
both repos — the private flake often holds the relevant config.

---

## NixOS Module Pattern

When a service has its own repo, the NixOS module lives there — not here:

- The service repo's `flake.nix` exports `nixosModules.default`
- This repo adds the service repo as a flake input and imports the module in the
  relevant host's `additionalModules`
- This keeps deployment config co-located with the code it deploys

When writing NixOS modules:
- Expose typed options with `lib.mkOption` — domain, ports, data directories,
  secrets file path, enable flag
- Use `DynamicUser = true` for systemd services where possible
- Pass secrets via `EnvironmentFile` pointing to a sops-managed path — never
  hardcode secrets
- Add `systemd.tmpfiles.rules` entries to create required directories

### Port Registry

Service ports are managed through a two-level registry rather than scattered
magic numbers:

- `modules/genebean/nixos/ports.nix` — defines the `genebean.ports` option type and
  declares fleet-wide ports (ssh, http, https, shared service ports). All entries
  default to `openFirewall = false`. Imported automatically via `nixosModules.genebean`.
- `modules/hosts/nixos/<hostname>/ports.nix` — host-specific ports plus any
  fleet-wide overrides (e.g. setting `openFirewall = true` for a port only that
  host exposes).

The `openFirewall` flag is not just documentation — hosts that use the registry
wire it directly to `networking.firewall` via `lib.pipe`:

```nix
networking.firewall = {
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
```

Reference ports in config as `config.genebean.ports.<name>.port` rather than
hardcoding numbers — this applies everywhere: service configs, nginx proxy
targets, container definitions, and the firewall. When the surrounding attrset
attribute name is already `port`, use `inherit` — statix rules W03/W04
(`manual_inherit` / `manual_inherit_from`) enforce this and will fail the build
if you use the verbose form where `inherit` would work:

```nix
# rejected by statix W04
port = config.genebean.ports.grafana.port;

# correct
inherit (config.genebean.ports.grafana) port;
```

When adding a service that other hosts need to know about (e.g. a shared API
endpoint referenced across hosts), declare it in the shared registry. When
adding a service local to one host, declare it in that host's `ports.nix`.
Never have one host's module import another host's `ports.nix` (or any other
file in another host's directory) to reach a port number - if it's needed by
more than one host, that's the signal to promote it to the shared registry
instead.

### LAN Address Map

`modules/genebean/data/addresses.nix` is the single source of truth for every
fixed homelab LAN address (static or UniFi DHCP reservation), devices Nix
doesn't manage included. `subnets` holds each UniFi network the repo uses
(CIDR, VLAN, gateway, DHCP pool or null); `hosts` is one attrset keyed by IP,
each address's network worked out from the CIDRs.

- Reference addresses through the `addresses` module arg, which every
  `lib/mk*.nix` builder passes (like `buzzChannels`):
  `addresses.byName.<name>`, `addresses.subnets.<id>.gateway` (and `.dns`,
  the same address: the UDM SE is every network's gateway and DNS),
  `inherit (addresses.subnets.<id>) prefixLength;`. Never hardcode a
  `192.168.x.y` literal in a module - add an entry and reference it.
- nspawn container configs are their own module tree and don't see host
  module args: pass it with `containers.<name>.specialArgs = { inherit
  addresses; };` (star1's containers, `hermes-agents.nix`).
- **Keep `hosts` in IP order** (numerically, grouped by network) for the
  benefit of humans reading the file to see what's taken. Nix doesn't depend
  on the order, so nothing enforces it - check placement before writing.
  Before picking a new address, look at the sorted map:
  `nix eval --raw --file modules/genebean/data/addresses.nix table`.
- A static address goes outside its network's DHCP pool. An entry inside a
  pool must be a UniFi DHCP reservation marked `dhcpReservation = true;`, or
  evaluation fails.
- Names are unique across all networks: a host's own LAN address is the bare
  hostname; an extra interface or nspawn container on that host is
  `<hostname>-<what>` (`nixnuc-services`, `star1-grafana`). The exception is
  nixnuc's containers, which are `nn-<what>` (`nn-immich`; `nn` is short for
  `nixnuc`), at most 12 characters: systemd-nspawn names a container's
  host-side interface `vb-<name>`, and hashes it past 15 characters, which
  nixnuc's bridge filters couldn't match.
- A duplicate IP is a Nix error by itself; importing the file also fails on
  a duplicate name or an address outside exactly one network.
- deploy-rs (`lib/mkDeployNode.nix`) SSHes to `addresses.byName.<hostname>`
  when the host has an entry, otherwise `<hostname>.technicalissues.us`,
  never Tailscale MagicDNS.

---

## genebean Module Pattern

`modules/genebean/` holds reusable, option-driven modules where platform
differences (NixOS / macOS / Ubuntu) are handled inside the module, not at the
call site. The goal is a Puppet-like abstraction: declare what you want once,
and the module figures out how to deliver it on each OS.

### Structure

```
modules/genebean/
  home/                  — home-manager layer (all platforms)
    default.nix          — { imports = [ ... ]; } — add new modules here
    plasma.nix           — genebean.plasma (desktop env, top-level namespace)
    programs/
      askpass.nix        — genebean.programs.askpass
      ghostty.nix        — genebean.programs.ghostty
      wezterm.nix        — genebean.programs.wezterm
    services/
      tailscale.nix      — genebean.services.tailscale
  darwin/                — nix-darwin system layer (macOS only)
    default.nix
    programs/
      ghostty.nix        — adds Homebrew cask when installViaHomebrew = true
      wezterm.nix
    services/
      tailscale.nix      — adds tailscale-app cask
  nixos/                 — NixOS system layer (NixOS only)
    default.nix
    plasma.nix           — enables plasma6, SDDM, KDE packages, xdg portal
    programs/
      askpass.nix        — sets programs.ssh.askPassword
    services/
      tailscale.nix      — configures services.tailscale + sops secret
```

Each `default.nix` is a plain `{ imports = [ ... ]; }` list. **Adding a module
means creating the file and one line in `default.nix` — flake outputs and lib
helpers stay unchanged.**

### Flake outputs and consumption

```nix
homeManagerModules.genebean = ./modules/genebean/home;
darwinModules.genebean      = ./modules/genebean/darwin;
nixosModules.genebean       = ./modules/genebean/nixos;
```

- All three lib helpers import `homeManagerModules.genebean` into the HM module list.
- `mkDarwinHost` additionally imports `darwinModules.genebean` as a nix-darwin system module.
- `mkNixosHost` additionally imports `nixosModules.genebean` as a NixOS system module.

Consumers set options — they never import module files directly.

### Namespacing conventions

Options mirror upstream naming to keep call sites readable:

| Namespace | Use for | Example |
|---|---|---|
| `genebean.programs.<name>` | User-facing applications | `genebean.programs.ghostty` |
| `genebean.services.<name>` | Background services | `genebean.services.tailscale` |
| `genebean.<name>` | Desktop environments and future meta-modules | `genebean.plasma` |

### Platform detection

`genebeanLib` is passed as `extraSpecialArgs` by all three lib helpers and is
available in any home-manager module:

```nix
{ genebeanLib, lib, pkgs, ... }:
```

| Helper | Value | Use for |
|---|---|---|
| `genebeanLib.isNixOS` | `true` in `mkNixosHost`, `false` elsewhere | NixOS vs other Linux |
| `pkgs.stdenv.hostPlatform.isDarwin` | stdlib | macOS detection |

`genebeanLib.isNixOS` is set explicitly per builder (not via `builtins.pathExists`)
to keep evaluation pure. Use it as the `default` for platform-varying options:

```nix
installViaNix = lib.mkOption {
  type    = lib.types.bool;
  default = genebeanLib.isNixOS;
};
```

For apps available as both a Nix package and a Flatpak, expose a
`linuxInstallMethod` option:

```nix
linuxInstallMethod = lib.mkOption {
  type    = lib.types.enum [ "flatpak" "nixpkgs" "none" ];
  default = "flatpak";  # or "nixpkgs" if no flatpak exists for this app
};
```

The module then acts on that option rather than installing via both paths.

### Darwin companion modules

When a feature needs a nix-darwin system-level action (e.g. adding a Homebrew
cask or MAS app), create a companion under `modules/genebean/darwin/`. The
companion reads the home-manager option via:

```nix
config.home-manager.users.${username}.genebean.<namespace>.<option>
```

`username` is available as a `specialArg` in all darwin system modules.

### NixOS companion modules

When a feature needs a NixOS system-level action (e.g. enabling a service,
setting system programs, configuring polkit), create a companion under
`modules/genebean/nixos/`. NixOS companions also read the home-manager option
via `config.home-manager.users.${username}.genebean.*` — the consumer only ever
sets the home-manager option, both layers respond automatically.

### Hermes agent roster

Hermes agents follow the same Home Manager consumer-declaration rule, even
though the NixOS companion creates their systemd-nspawn containers. The
companion cannot enumerate the keys of the resolved Home Manager
`hermesAgents` attrset without creating a module-system cycle, so the roster
must be plain data available before either module configuration is evaluated.

`modules/hosts/nixos/tcan-left/hermes/agent-names.nix` is the single roster
source. `mkNixosHost` automatically imports the optional
`modules/hosts/nixos/<hostname>/hermes/agent-names.nix` path, using an empty
list for hosts without one. It derives each
`modules/hosts/nixos/<hostname>/hermes/<name>/home.nix` path, imports those
modules into Home Manager, and passes the same names to the NixOS companion as
a `specialArg`. This repository-local `builtins.pathExists` check remains
pure because the checked path is inside the fixed flake source; do not use the
same pattern to probe ambient system paths. All actual agent settings remain
under `genebean.services.hermesAgents.<name>` in the Home Manager modules.

To add an agent, create `hermes/<name>/home.nix` and add `"<name>"` to
`agent-names.nix`. Do not add the name to the reusable genebean module or
maintain a second roster.

### Adding a new genebean module

1. **Home layer** — `modules/genebean/home/programs/<name>.nix`:
   define `options.genebean.programs.<name>.*` and
   `config = lib.mkIf cfg.enable { ... }`. Add to `home/default.nix`.

2. **Darwin companion** (if needed) — `modules/genebean/darwin/programs/<name>.nix`:
   read `config.home-manager.users.${username}.genebean.programs.<name>.*`,
   add Homebrew cask/formula/MAS entry. Add to `darwin/default.nix`.

3. **NixOS companion** (if needed) — `modules/genebean/nixos/programs/<name>.nix`:
   read the same HM option path, configure system-level NixOS options.
   Add to `nixos/default.nix`.

4. **Call site** — set `genebean.programs.<name>.enable = true` in `all-gui.nix`,
   a shared module, or a host file. No imports needed.

5. **Regenerate docs** — any new/changed option under `genebean.*` needs
   `nix run .#update-docs` re-run and `docs/genebean-options.md` committed;
   see Code Quality Gates below - CI enforces this.

---

## Sorting Conventions

Sorted/alphabetical, always, with a small set of positional exceptions. None
of this is enforced by `nix fmt`/deadnix/statix - it's a manual-review
discipline, so check placement *before* writing an edit (where does this key
sort? does its parent path already appear elsewhere in this block?), not as
a cleanup pass after. The recurring failure mode is appending a new key
wherever is narratively convenient mid-edit - end of the list, or next to
whatever's currently being touched - instead of its correct position on the
first pass.

**Nix attrset keys**: alphabetical, except three keys that come first, in
this order, when present:

1. `imports` - always the very first key in the attrset.
2. `stateVersion` (`system.stateVersion` / `home.stateVersion`) - immediately
   after `imports`.
3. `enable` - immediately after those, first among the remaining keys.
4. `extraConfig` in an nginx `virtualHosts.<vhost>` block - always last,
   after everything else in that block (not sorted into alphabetical
   position). Scoped to that one nginx context, not a general exception.

Everything else sorts alphabetically. For a multi-segment statement sitting
as a top-level key (e.g. `systemd.services.vector.serviceConfig.EnvironmentFile
= ...;` alongside `services` or `sops`), sort by the first segment only
(`systemd`), not the full dotted path.

Fold multiple assignments to the same parent attrset into one block rather
than repeating the parent path - `systemd.services = { foo = { ... }; bar =
{ ... }; };`, not two separate `systemd.services.foo = { ... };` and
`systemd.services.bar = { ... };` statements. Same for `sops.secrets` /
`sops.templates`: one `sops = { secrets = ...; templates = ...; };`, not
separate top-level `sops.secrets.x = ...;` statements scattered through the
file.

**NixOS `services = { ... }` blocks**: sort the service keys alphabetically
(`fail2ban`, `mysql`, `mysqlBackup`, `nginx`, `restic`, `wordpress`).

**`ports.nix` files** (both `modules/genebean/nixos/ports.nix` and each
host's own `modules/hosts/nixos/<hostname>/ports.nix`) are a deliberate
exception to alphabetical: entries are grouped by category (e.g. "Firewalled
TCP services", "UDP services" - see the file for the actual categories) and
sorted by **port number ascending** within each category, not alphabetically
by service name. Keep new entries in one category rather than starting a
second "continued" section for the same category further down the file.

When a host's entry no longer carries its own `port = N;` line because the
number now lives in the shared registry (`modules/genebean/nixos/ports.nix`)
and only `openFirewall` is set locally, sorting by number is impractical -
there's no number left in the file to sort by. Put these in their own
section within the category (e.g. "Firewalled TCP services, port registered
fleet-wide") and sort that section **alphabetically by name** instead.

**`modules/genebean/data/addresses.nix`** is the other exception: its
`hosts` attrset stays in **IP order** (numerically, grouped by network),
`subnets` stays in network order, each host entry has `name` first, and each
DHCP pool reads `start` then `end`. Everything else in it is alphabetical -
see LAN Address Map above.

**README/doc bullet lists**: alphabetical, not insertion order, and not
mirroring another file's ordering (e.g. don't copy `.pre-commit-config.yaml`'s
hook execution order for a tools list in a README). Insert new entries in
correct alphabetical position, not appended at the end.

---

## Code Quality Gates

Before pushing any `.nix` change:

```bash
nix fmt .          # nixfmt-tree — formats all Nix files
nix run .#deadnix  # finds dead code
nix run .#statix   # lints for common issues
```

Before pushing any `.py` change (e.g. `pkgs/*/generator.py`-style scripts):

```bash
nix run nixpkgs#ruff -- check .
nix run nixpkgs#ruff -- format --check --diff .
```

Before pushing any `.sh` change (e.g. the `pkgs/*/*.sh` scripts that
`writeShellApplication` loads as the program body):

```bash
git ls-files -z -- '*.sh' | xargs -0 nix run nixpkgs#shellcheck --
```

Fragments that `writeShellApplication` wraps (e.g. `pkgs/nixdiff`) have no
shebang, so they start with a `# shellcheck shell=bash` directive. Shellcheck
treats any comment that begins `# shellcheck ` as a directive, so don't start
prose comments that way. Editing `pkgs/nixdiff` changes every host's closure
hash, which is expected and fine - it just rebuilds.

Pre-commit hooks enforce all of the above automatically after `pre-commit
install`. CI (`.github/workflows/validate.yml`) mirrors the same checks.

**After adding or changing any `genebean.*` option** (home, darwin, or nixos
layer), regenerate the rendered docs and commit the result:

```bash
nix run .#update-docs   # writes docs/genebean-options.md
```

CI's `docs` job re-runs this and fails the build if `docs/genebean-
options.md` doesn't match what's committed - "stale generated docs" is not
a warning, it's a hard CI failure.

**Also run `nix build .#nixosConfigurations.<hostname>.config.system.build.toplevel`**
for the affected host before pushing whenever `flake.nix`, `flake.lock`, or a
host module changes. The Nix sandbox is authoritative; remote CI failures are
slow to diagnose.

---

## Commit and PR Hygiene

- Write commit messages as descriptions of what the code **is**, not what changed.
  For non-trivial commits, include a body: one short paragraph per major component
  describing what it does, key decisions, and any non-obvious constraints. A
  subject line alone is not sufficient for features. Reserve before/after framing
  for bug fixes only.
- Follow standard git formatting norms: subject line ≤ 50 characters, body lines
  wrapped at ≤ 72 characters. Check actual line lengths before committing
  (`git log -1 --format=%B | awk '{ print length }' | sort -rn | head`) rather
  than assuming prose reads as the right width — it's easy to drift past 72 when
  writing a detailed multi-paragraph body.
- Incremental local commits are fine as a working tool, but squash before pushing.
  What reaches the remote should reflect the final, complete state of the work.
  Multiple commits in a pushed PR are only justified for genuinely independent
  logical concerns.
- If a follow-up fix is caught after committing (even after pushing), amend
  immediately and silently — use `--force-with-lease` if already pushed.
- After every push that changes what a PR does, update the PR description:
  `gh pr edit <N> --body "..."`. Base it entirely on `git log main..HEAD`.
- When writing `gh pr create` or `gh pr edit` bodies containing backticks, use
  `PREOF` (not `EOF`) as the heredoc delimiter — backticks inside
  `$(cat <<'EOF' ... EOF)` are interpreted as command substitution by the outer
  shell; `PREOF` prevents this.
- Do not bundle unrelated changes in a single commit.

---

## Git Branch Workflow

- Start new work from a fresh main:
  `git checkout main && git pull`, then `git checkout -b <branch-name>`
- Delete merged branches locally after the PR merges: `git branch -d <old-branch>`
- Only rebase when there is actual divergence from main. Check
  `git log --oneline origin/main..HEAD` before opening a PR — if main has not
  moved ahead of your branch base, rebasing rewrites SHAs for no reason.

---

## Skills

Project-specific Claude Code skills live in `.claude/skills/` and are committed
to this repo (`.gitignore` tracks `skills/` but ignores the rest of `.claude/`).
Add new skills there when a workflow is worth automating.

---

## What NOT to Change Without Asking

- `flake.lock` — only update intentionally with `nix flake update [input]`
- `.sops.yaml` — changing key rules requires re-encrypting secrets; confirm before touching
- `system.stateVersion` — must stay at the NixOS version the host was first installed on
- This `AGENTS.md` file itself — propose changes rather than silently editing

---

## NixOS 26.11 — Upgrade Notes

The flake tracks `nixos-26.11` (with matching home-manager, nix-darwin,
simple-nixos-mailserver and system-manager branches), so every host builds
from it. These notes cover what the 26.05 → 26.11 move changed, for anyone
rebuilding a host or tracing why config looks the way it does.

**Workarounds retired** - 26.11 ships these in-tree, so nothing imports
NixOS modules from `nixpkgs-unstable` anymore:
- crowdsec: the rewritten module (`modules/shared/nixos/crowdsec.nix`) - no
  `disabledModules`, no unstable module import, no unstable package pin
- forgejo-runner 13.3.0 (`modules/hosts/nixos/nixnuc/forgejo.nix`)
- mcp-nixos is plain `pkgs.mcp-nixos`; `nixpkgs-multiverse` stays wired up
  but nothing pins through it right now
- dolt still comes from `nixpkgs-unstable` (`dolt-beads-server.nix`) only
  because unstable's version is newer - not a module workaround

**Breaking changes handled**:
- Grafana's bundled datasources moved into `pkgs.grafanaPlugins` -
  `declarativePlugins` must list every datasource plugin in use (star1's
  `containers/grafana.nix` lists `tempo` alongside the VictoriaMetrics ones)
- simple-nixos-mailserver removed its `nixosModule` alias - import
  `inputs.simple-nixos-mailserver.nixosModules.default` (hetznix01's import
  lives in the private flake)
- simple-nixos-mailserver also removed `localDnsResolver` (which enabled
  kresd) and now asserts a local caching, DNSSEC-validating resolver exists -
  hetznix01 runs `services.knot-resolver` (Knot Resolver 6, upstream's
  recommendation) as its system resolver, with systemd-resolved off: the
  mailserver warns while resolved is on (NixOS ships it with DNSSEC
  validation off), and resolved also sat in front of the old kresd so it
  was never used. Tailscale runs with `--accept-dns=false` there; Knot
  Resolver forwards the tailnet domain to MagicDNS instead
- `services.journald.extraConfig` is gone - use
  `services.journald.settings.Journal` (pigate)
- Nextcloud dropped `config.adminuser`/`config.adminpassFile` - they only
  seeded first install; create admins with `nextcloud-occ` (nixnuc)
- `pinchflat` is marked insecure - nixnuc runs the `pinchflat-ngx` fork
  instead, whose DB migrations are one-way. The live DB is
  `/var/lib/pinchflat/db` on the root disk, not on ZFS (`orico/pinchflat`
  only holds a stale copy), and no pre-switch backup was kept, so there is
  no way back to upstream
- atticd (nixnuc) names its postgres role in `database.url`
  (`user=atticd`): inside 26.11's sandbox its DynamicUser name no longer
  resolves, so sqlx connected as "anonymous" and peer auth refused it
- `writeNginxConfig` (every `services.nginx` config) now runs
  `sed 's/ ;/;/g'` over the whole generated nginx.conf, quoted strings
  included - inline text such as `return 200 '... ;)'` silently loses
  the space. Serve such text from a file instead (pigate's default vhost
  uses `pkgs.writeTextDir` + `tryFiles`)
- `rustPlatform`'s cargoSetupHook now links nixpkgs' copies of common C
  libraries (aws-lc, openssl, zstd, ...) instead of crates' vendored ones -
  a Rust package must list them in `buildInputs` (`pkgs/buzz-cli` needs
  `aws-lc`), or set `dontCargoUseSystemLibs = true` to opt out
- lego 5 defaults ACME certificates to ec384 keys, so every cert re-issued on
  the first 26.11 activation. No host publishes TLSA records, so nothing pins
  the old key type
- home-manager warns when both fzf and atuin bind Ctrl-R - the shared HM
  config empties `programs.fzf.historyWidget.command` so atuin owns it
- `gomuks` was removed from nixpkgs and dropped from the shared HM packages

**Policy, not a pin**: bcachefs hosts (star1, tcan-left) deliberately use
`pkgs.linuxPackages_latest` (mainline). The out-of-tree bcachefs module is
developed against mainline and has broken on the LTS line before; keep them
there across channel bumps and let CI confirm the module still builds.

**hermes-agent 1.0.x**: the Hermes fleet on tcan-left runs hermes-agent
1.0.x, which builds against the nixos-unstable rev in its own `flake.lock`,
not ours. Its patchelf patch fails on 26.11's patchelf 0.15.2
(NousResearch/hermes-agent issue 154275). Restore the `nixpkgs` follows on
that input once upstream fixes it; see the comment on the input in
`flake.nix`.

### Still applies from 26.05 (when rebuilding from scratch)

These 26.05 changes are already reflected in the current config; keep them
in mind if a host's config is rewritten or a new host is added.

**wpa_supplicant hardening** (affects all WiFi hosts):
- Set `networking.wireless.interfaces = ["<iface>"]` explicitly — auto-detection
  reads `/sys/class/net` which is not mounted in the hardened sandbox
- Set `owner = "wpa_supplicant"` on the sops wifi_creds secret — the daemon
  runs unprivileged and cannot read root-owned files
- The service is named `wpa_supplicant-<iface>.service`, not
  `wpa_supplicant.service` — use that in `restartUnits` and any `wants`
- Interface names: kiosk-entryway uses `wlp3s0`, kiosk-gene-desk uses `wlan0`

**simple-nixos-mailserver API**:
- `mailserver.certificateScheme` is gone → use `mailserver.x509.useACMEHost`
- `mailserver.loginAccounts` is now `mailserver.accounts`
- `config.services.dovecot2.user` no longer exists → hardcode `"dovecot2"`
