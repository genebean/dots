# Dots

This repo is a Nix flake that manages most of my setup on macOS and fully manages machines I have that run NixOS as their operating system. It also contains as much configruation as I can make work on other Linux distros such as Ubuntu.

- [Flake structure](#flake-structure)
- [Deploying](#deploying)
- [Formatting and CI](#formatting-and-ci)
- [Historical bits](#historical-bits)
- [Host Bootstrapping](#host-bootstrapping)
  - [Replacements](#replacements)
    - [Raspberry Pi kiosks (`kiosk-gene-desk`, and any future host built the same way)](#raspberry-pi-kiosks-kiosk-gene-desk-and-any-future-host-built-the-same-way)
  - [Net-new Hosts](#net-new-hosts)
    - [Adding a new macOS host](#adding-a-new-macos-host)
      - [Extras steps not done by Nix and/or Homebrew and/or mas](#extras-steps-not-done-by-nix-andor-homebrew-andor-mas)
        - [Setup sudo via Touch ID](#setup-sudo-via-touch-id)
        - [Atuin](#atuin)
        - [Mouse support](#mouse-support)
    - [Adding a NixOS host (nixos-anywhere)](#adding-a-nixos-host-nixos-anywhere)
      - [Notes](#notes)

## Flake structure

- `flake.nix` defines inputs, outputs, and instantiates host configurations via `lib/` functions
- `lib/` contains helper functions:
  - `mkNixosHost` - constructs NixOS system configurations
  - `mkDarwinHost` - constructs nix-darwin system configurations
  - `mkHomeConfig` - constructs Home Manager configurations
  - `genebeanLib` - shared platform-detection helpers passed to all modules via `extraSpecialArgs`
- `modules/` contains Nix modules organized by type:
  - `modules/genebean/` - reusable, option-driven modules under the `genebean.*` namespace
    - `modules/genebean/home/` - Home Manager modules; exposed as `homeManagerModules.genebean`
    - `modules/genebean/darwin/` - nix-darwin companion modules; exposed as `darwinModules.genebean`
  - `modules/shared/` - shared modules imported by multiple hosts
    - `modules/shared/home/general/` - Home Manager config for all GUI users
    - `modules/shared/home/linux/` - Home Manager config for Linux-specific apps
    - `modules/shared/nixos/` - NixOS modules (i18n, flatpaks, restic, etc.)
  - `modules/hosts/` - host-specific configurations
    - `modules/hosts/nixos/` - NixOS host configs and hardware configs
      - `modules/hosts/nixos/tcan-left/hermes/` - the Hermes AI agent fleet (one systemd-nspawn container per agent persona); see that directory's `agent-names.nix` for the roster
    - `modules/hosts/darwin/` - macOS host configs
    - `modules/hosts/home-manager-only/` - Home Manager-only configs

The Hermes roster is a standalone list of names because it must be available
before either the NixOS or Home Manager module configuration is evaluated.
`mkNixosHost` automatically loads
`modules/hosts/nixos/<hostname>/hermes/agent-names.nix` when it exists,
defaulting to an empty list otherwise. It derives each
`hermes/<name>/home.nix` module path from that list, imports those modules
into Home Manager, and passes the same names to the NixOS companion as a
recursion-safe index. All agent configuration still goes through
`genebean.services.hermesAgents` on the Home Manager side.

## Deploying

Local changes are applied with the `nixup`/`nixdiff` aliases (see `AGENTS.md`
for the exact commands they wrap). For deploying to a remote host without
SSHing in and running `nixup` by hand, use
[deploy-rs](https://github.com/serokell/deploy-rs):

```bash
deploy .#<host>                # build, copy, activate, confirm
deploy .#<host> --dry-activate # preview without switching
```

`deploy` is installed on `mightymac` and the home-manager-only hosts. On any
other machine, `nix run .#deploy-rs -- .#<host>` runs the same binary. It is
nixpkgs' deploy-rs, served from cache.nixos.org, so nothing compiles: the
deploy-rs flake's own build is in no binary cache and compiles ~70 Rust
crates, both on the workstation and - through the `activate-rs` wrapper in
each node's profile - on the target, which is painful on an SD-card host like
pigate. `lib/mkDeployNode.nix` overlays nixpkgs' package into deploy-rs's
`activate.*` helpers (the override deploy-rs's own README documents) so the
wrapper uses it too. `nix run .#deploy-with-retry -- .#<host>` wraps
`deploy` and, if the first attempt fails, waits for SSH to come back and tries
once more.

Every node in `deploy.nodes` (`flake.nix`) builds itself (`remoteBuild =
true`), so this can be run from any machine that can reach the target over
SSH - not just `mightymac`. The SSH target (`lib/mkDeployNode.nix`) is:

- the host's LAN address from `modules/genebean/data/addresses.nix`, for
  every LAN host with a fixed address (static or DHCP reservation);
- `<host>.technicalissues.us` for hosts off the LAN (the Hetzner VPSes);
- an explicit `sshHost` in `flake.nix` otherwise (none today). A LAN
  machine on a plain DHCP lease would use the name the UDM registers for
  it, `<host>.home.technicalissues.us`, but a DHCP reservation listed in
  `addresses.nix` is preferred.

Never Tailscale MagicDNS: a deploy that restarts tailscaled kills its own
SSH session when it runs over Tailscale, and a host waiting on Tailscale
re-auth stalls the deploy. `deploy .#<host> --hostname <target>` still
overrides the target for a single run.

The LAN addresses assume you're deploying from the LAN. Off-site, they're
reached through nixnuc's Tailscale subnet route (`192.168.20.0/22`), so
deploying nixnuc itself from off-site still runs through its own tailscaled
and can still cut its own session.

**Cache first for the low-power hosts.** deploy-rs does remote builds for
`pigate`, `kiosk-gene-desk` and `kiosk-entryway` like every other node
(`remoteBuild = true`): the build runs on the host itself, which downloads
whatever Attic and the public caches have and builds the rest. On these
hosts that rest should be nothing, so always run `cache-host` before
deploying to them, `--dry-activate` included. That puts the whole closure
in Attic first, and the host only downloads. The two Raspberry Pi 4s run
from SD cards with no build host to fall back on; `kiosk-entryway` is a
Celeron 887 on slow WiFi.

Even fully cached, the host still builds a few tiny derivations itself
(systemd unit files, `/etc` entries and the like) - Nix never downloads
those, so seeing them build is expected. See
[Pre-seeding the Attic cache](#pre-seeding-the-attic-cache-cache-host).

deploy-rs's automatic rollback (magic-rollback) is the main reason to use it
over a manual `nixos-rebuild switch --target-host`: if the new generation
breaks SSH connectivity, it rolls back on its own - important for
`kiosk-entryway` and `kiosk-gene-desk`, which have no keyboard normally
attached and would otherwise need a physical visit to recover.

`--skip-checks` is required when deploying from `mightymac` specifically:
deploy-rs's own pre-deploy `nix flake check` tries to build every system's
derivations locally regardless of any node's `remoteBuild` setting, and
mightymac can't build `x86_64-linux` at all (no local builder for it). Run
`nix flake check` separately beforehand instead - it validates the same
things without attempting to build anything locally that can't be.

Scope: all NixOS hosts plus `mightymac`. Home-manager-only hosts stay on
their existing `darwin-rebuild`/`home-manager switch` workflows.

### Pre-seeding the Attic cache (`cache-host`)

Hosts that should not build packages themselves - the Raspberry Pis
(`pigate` and `kiosk-gene-desk`, both on SD cards) and `kiosk-entryway` (a
Lenovo Q190) - pull their closures from the self-hosted Attic cache. CI usually pushes the system closure first, but it only runs on
pull requests and a weekly sweep, and it never builds the deploy-rs profile
(system closure plus the small `activate-rs` wrapper) - so
a missing path silently gets built on the target. `cache-host` closes that
gap from the workstation, before deploying:

```bash
nix run .#cache-host -- <host> --check   # read-only: is it cached?
nix run .#cache-host -- <host>           # build, push to Attic, verify, gc
```

Every deploy to one of these hosts, then, is these steps in order, all from
one checkout at one commit:

```bash
nix run .#cache-host -- pigate                  # wait for "Done: ... now in Attic"
deploy .#pigate --skip-checks --dry-activate    # optional preview
deploy .#pigate --skip-checks                   # or --boot, then reboot
```

Re-run `cache-host` after any change to the checkout, even an uncommitted
one: a different tree is a different store path, and the deploy then builds
whatever Attic does not have on the host itself.

For a host of a different architecture than the machine you run it on, it
builds in the remote builder's store (default `gene@hetznix02`) over SSH as
you, copies the result back, and runs `attic push` with your own Attic
credentials. The copy back uses `--no-check-sigs` because the builder does
not sign its outputs yet. Afterwards it runs `nix store gc` to free the local
copy (`--no-gc` skips that). Run it from the same checkout you deploy from:
the closure's store path depends on every tracked file.

## Nix on home-manager-only hosts

The Ubuntu hosts run upstream Nix, installed with the official
[Nix installer](https://github.com/NixOS/nix-installer) that the NixOS
community and the Nix team maintain: the same Nix the NixOS hosts and
`mightymac` get from nixpkgs. Once system-manager has switched, it owns
`/etc/nix/nix.conf` (`modules/hosts/home-manager-only/system.nix` and
`modules/genebean/system-manager/nix-caches.nix`), rendered from
`nix.settings` like on NixOS. The installer still owns the daemon: its
`nix-daemon` unit runs the Nix in root's default profile.

**Installing.** `--extra-conf` makes you a trusted user from the start, so
the first switch can use the flake's caches and compiles nothing.
system-manager replaces that `nix.conf` on its first switch:

```bash
curl -sSfL https://channels.nixos.org/nix-latest/nix-installer | sh -s -- install --enable-flakes --extra-conf "trusted-users = root $USER"
```

Open a new shell, then switch system-manager and home-manager once by hand
(after that, `nixup` does both):

```bash
nix run --accept-flake-config ~/repos/dots#system-manager -- switch --sudo --nix-option accept-flake-config true --flake ~/repos/dots#$(whoami)-$(uname -m)-linux
nix run --accept-flake-config github:nix-community/home-manager/release-26.11 -- switch --flake ~/repos/dots#$(whoami)-$(uname -m)-linux
```

Then restart the daemon once so it reads system-manager's `nix.conf`. Later
switches restart it themselves, through `nix-daemon-reload.path`, but that
watcher only appears during the first switch, after `nix.conf` was written:

```bash
sudo systemctl restart nix-daemon
```

**Upgrading Nix**, per the installer's README:

```bash
sudo -i nix upgrade-nix
```

**Uninstalling.** Deactivate system-manager first, which puts the
installer's `nix.conf` back, then use the installer's receipt:

```bash
sudo /nix/var/nix/profiles/system-manager-profiles/system-manager/bin/deactivate
/nix/nix-installer uninstall
```

## Formatting and CI

This repo uses the following tools for code quality:

- **deadnix** - Finds unused code in Nix files.
- **nixfmt** - Formats Nix files. Run `nix fmt .` to format all files.
- **ruff** - Lints and formats Python files (e.g. `pkgs/*/generator.py`-style scripts).
- **shellcheck** - Lints shell scripts (`*.sh`, including the ones `pkgs/` loads into `writeShellApplication`).
- **statix** - Checks Nix code for common issues and style problems.

Pre-commit hooks are configured in `.pre-commit-config.yaml` and run automatically before commits. 
Run `pre-commit install` after checkout to make sure it gets used.

CI validation is defined in `.github/workflows/validate.yml` and mirrors what is done by pre-commit.

## Option docs

`docs/genebean-options.md` is generated from the `genebean.*` option declarations
(the `description`s in every `mkOption`) via `pkgs.nixosOptionsDoc` - the same
mechanism NixOS/home-manager/nix-darwin use for their own options references.
Run `nix run .#update-docs` after changing any `genebean.*` option to
regenerate it; `nix build .#genebean-options-doc` alone just leaves the
rendered Markdown in the Nix store without writing it back into the repo.

## Historical bits

This repo historically contained my dot files. Historically symlinked files on Windows are still in `windows/`. Everything else is just in git history now.

## Host Bootstrapping

### Replacements

Sometimes hosts, or their storage, need replacing... sepcially ones that run on SD cards like `kiosk-gene-desk`. When that time comes, here is how to get it back up and running.

#### Raspberry Pi kiosks (`kiosk-gene-desk`, and any future host built the same way)

These hosts use `disko` for partitioning, `impermanence` for a tmpfs root
(wiped every boot, with an explicit persist allowlist), and
`nixos-anywhere` for install - not a flashed system image. `disko` wipes
the target disk from scratch every time, so this is the same process for
a first-time install and a full replacement (dead SD card, etc).

1. **Build the installer image** (on mightymac, or anywhere with the
   flake): `nix build .#rpi4-installer`. This is a generic
   `nixos-raspberrypi` installer image, pre-decompressed so Raspberry Pi
   Imager can flash it directly - it silently corrupts the card if you
   hand it the raw `.img.zst` instead, since Imager doesn't decompress
   zstd itself. `result` is the flashable `.img` file.

2. **Flash it to a USB drive**, not the SD card - Raspberry Pi Imager,
   "Use custom image", pick `result`.

3. **Connect a display and boot the Pi from that USB drive with the SD
   card removed.** Both matter: `nixos-anywhere`/`disko` can't
   repartition a disk the system is currently running from, and a Pi's
   boot order can prefer the SD card over USB if one's already inserted -
   booting from USB with no SD card present avoids that ambiguity
   entirely. A display is required too: the installer sets a random root
   password on boot and prints it on screen along with its IP - read both
   off the display. You'll need the password again for `nixos-anywhere`
   in step 5. Once it's up, insert the SD card - it's just a second,
   currently-empty disk to the running installer at this point, safe to
   insert at any time after boot.

4. **Seed the bootstrap files.** `disko` wipes `/persist` from scratch,
   so the sops age key has to exist on the target *before*
   `nixos-install`'s activation runs, or `sops-install-secrets` fails on
   first boot with no way to recover short of a manual SSH patch. From
   the repo root:

   ```bash
   scripts/prep-install-bootstrap.sh <hostname>
   ```

   This derives the age key from a per-host SSH key already in
   `modules/shared/secrets.yaml`, seeds a clock file so the fresh boot's
   NTP sync starts from a real floor instead of the image build's
   fallback date (no RTC on these Pis), and tags the last 5 restic
   snapshots already in the backup repo for that hostname as
   `pre-reinstall`, so they survive the fresh install's own backup
   rotation - this talks to the repo directly (mightymac is already a
   valid recipient for the restic secrets), so it works regardless of
   whether the host being replaced is still reachable. Confirm the
   derived age recipient printed at the end matches the host's entry in
   `.sops.yaml` before continuing.

5. **Install:**

   ```bash
   nixos-anywhere --flake ~/repos/dots#<hostname> \
     --extra-files ./nixos-anywhere-extras-<hostname> root@<installer-ip>
   ```

   It'll prompt for the root password from step 3 to make its initial SSH
   connection, then reboots into the real system when done.

6. **Restore state.** SSH in once it's back up, then:

   ```bash
   sudo kiosk-restic-full-restore          # lists available snapshots
   sudo kiosk-restic-full-restore <id>     # restores from a specific one
   ```

   Use the specific `pre-reinstall`-tagged snapshot ID from step 4, not
   whatever's newest - a boot-triggered catch-up backup on the fresh
   install can capture empty state and become "latest" before you get a
   chance to restore, so the tool never guesses for you. This restores
   Home Assistant's `hass-browser_mod` chromium registration, atuin's
   sync-server login, and the tailscale node identity, and stops/starts
   the affected services itself.

7. Verify: chromium shows the kiosk page (browser_mod registered in Home
   Assistant), `atuin status` shows a recent sync, `tailscale status`
   shows the expected node name (if it comes up suffixed like
   `<hostname>-1`, the old pre-replacement node is probably still listed
   as active in the Tailscale admin console under the plain name - remove
   it there).

### Net-new Hosts

The directions below are all a bit dated and likely incomplete 😔 They will be updated as time make practical.

#### Adding a new macOS host

1. run `xcode-select --install` to install the command-line developer tools (this includes the Apple's stock version of Git).
2. create ed25519 ssh key via `ssh-keygen -t ed25519`
3. add key to GitHub account
4. run macOS graphical installer from https://determinate.systems/posts/graphical-nix-installer
5. run `mkdir ~/repos`
6. run `cd ~/repos`
7. run `git clone git@github.com/genebean/dots`
8. create keys for [SOPS](https://georgheiler.com/post/sops/) via `mkdir -p ~/Library/Application\ Support/sops/age && nix run nixpkgs#ssh-to-age -- -private-key -i ~/.ssh/id_ed25519 > ~/Library/Application\ Support/sops/age/keys.txt && nix run nixpkgs#ssh-to-age -- -i ~/.ssh/id_ed25519.pub  >~/Library/Application\ Support/sops/age/pub-keys.txt`
9. run `cat ~/Library/Application\ Support/sops/age/pub-keys.txt |pbcopy`
10. edit `.sops.yaml` and:
    1. paste copied data into a new line under keys
    2. add creation rule
    3. add to common rule
11. run `mkdir modules/home-manager/hosts/$(hostname -s)`
12. run `nix run nixpkgs#sops -- modules/home-manager/hosts/$(hostname -s)/secrets.yaml`
13. Add entries for 
    - `local_private_env` containing anything you want exported as env vars or local aliases that you want to keep private
    - `tailscale_key`
14. create `modules/home-manager/hosts/darwin/$(hostname -s)/<username>.nix` based on needs for this machine
15. run `mkdir modules/hosts/darwin/$(hostname -s)`
16. create `modules/hosts/darwin/$(hostname -s)/default.nix` based on need for this machine
17. add entry to `flake.nix`
18. if not a fresh install of macOS,
    - run `brew leaves` and look for things installed from taps you don't want any more
    - uninstall the program and the tap if not adding it to nix
19. run `git add .`
20. run `git status` - it should look something like this:
    ```bash
    gene.liverman@mightymac dots % git status
    On branch main
    Your branch is up to date with 'origin/main'.

    Changes to be committed:
      (use "git restore --staged <file>..." to unstage)
      modified:   .sops.yaml
      modified:   flake.nix
      new file:   modules/home-manager/hosts/mightymac/gene.liverman.nix
      new file:   modules/home-manager/hosts/mightymac/secrets.yaml
      new file:   modules/hosts/darwin/mightymac/default.nix
    ```
21. run `sudo mv /etc/nix/nix.conf{,.before-nix-darwin}`
22. run `sudo mv /etc/zshenv{,.before-nix-darwin}`
23. run `nix run --extra-experimental-features 'nix-command flakes repl-flake' nix-darwin -- check --flake ~/repos/dots`
24. Run `nix run --extra-experimental-features 'nix-command flakes repl-flake'  nix-darwin -- switch --flake ~/repos/dots`
    - if prompted, run `sudo mv /etc/shells{,.before-nix-darwin}`
    - if prompted, run `sudo mv /etc/zshenv{,.before-nix-darwin}`
    - if prompted, you may also have to move or remove `~/.zshrc`
    - on the first (or several) run(s) homebrew may well fail due to previously installed casks or programs in `/Applications`. You may have to run `brew install --force <package name>` to fix this
    - you may have to run brew multiple times to fix things
25. in Settings > Privacy & Security > App Management you will need to allow iTerm
26. After the nix command finally works, open a new iTerm window and it should have all the nixified settings in it.
27. Go into iTerm2's preferences and use the Hack Nerd Mono font so that the prompt and other things look right. You will likely also want to adjust the size of the font.

##### Extras steps not done by Nix and/or Homebrew and/or mas

###### Setup sudo via Touch ID

1. run `sudo cp /etc/pam.d/sudo_local{.template,}` - this will generate a popup asking permission
2. run `sudo nvim /etc/pam.d/sudo_local` and uncomment line as directed by top comments
3. save via `!w` which will generate a popup asking permission

###### Atuin

Nix installs and configures Atuin, but you still need to log into the server:

1. run `atuin import auto` to import the shell history from before Atuin was installed and running
2. run `read -s akey` and enter the encryption key
3. run `read -s apass` and enter the user password
4. run `atuin login --key=$akey --password=$apass --username=gene`

###### Mouse support

- [Logitech M720 Triathlon mouse](https://support.logi.com/hc/en-us/articles/360024698414--Downloads-M720-Triathlon-Multi-Device-Mouse)

#### Adding a NixOS host (nixos-anywhere)

This is the verified, current procedure - confirmed end-to-end while onboarding
`tcan-left` (a MacPro6,1).

1. **Build the installer ISO** - the same one every time, bcachefs support
   included regardless of what the target actually uses:
   ```bash
   nix build .#bcachefs-installer-iso
   ```
   Flash `result/iso/*.iso` to a USB drive (`dd`, Balena Etcher, Rufus - any
   of them, it's a standard ISO).

2. **Boot the target from that USB**, connected to ethernet, no SD card or
   other disks that shouldn't be touched still attached. A display and
   keyboard are required for this step: the console prompts you to type a
   password for **`root`** - note it down, you'll need it for SSH. Find the
   IP it got via DHCP either on the console itself, or via your
   router/switch's DHCP client list (UniFi, etc.) by matching the new device
   that appears around boot time. Set a DHCP reservation for that MAC address
   now - a later reboot can otherwise land on a different IP mid-install.

3. **Inspect the live installer** to gather real hardware facts:
   ```bash
   ssh root@<installer-ip> "lsblk -o NAME,SIZE,TYPE,MODEL,TRAN && ip -brief link && nproc && free -h && ls /sys/firmware/efi 2>&1 | head -1"
   ssh root@<installer-ip> "ls -la /dev/disk/by-id/ | grep -v -- '-part'"
   ```
   Use the **stable by-id disk path** from the second command, not
   `/dev/sda` - the boot USB itself shows up as a separate disk and must
   never be a disko target.

4. **Generate `hardware-configuration.nix`**:
   ```bash
   ssh root@<installer-ip> "nixos-generate-config --no-filesystems --show-hardware-config" > modules/hosts/nixos/<hostname>/hardware-configuration.nix
   ```

5. **Write `disk-config.nix`** (disko) using the by-id path from step 3. See
   `modules/hosts/nixos/tcan-left/disk-config.nix` for a bcachefs example
   (3-subvolume split: `/`, `/nix`, `/var/lib`). **If using bcachefs, every
   bcachefs-typed partition needs an explicit, non-empty `label`** - disko
   always passes `--label=${label}` to `bcachefs format`, and a blank one
   fails with a cryptic `Invalid argument (os error 22)`.

6. **Create `home-<username>.nix`** - `mkNixosHost` hard-requires
   `modules/hosts/nixos/<hostname>/home-${username}.nix` to exist (the path
   is unconditional in `lib/mkNixosHost.nix`); the build fails with `error:
   Path '.../home-gene.nix' does not exist in Git repository` without it.
   See `modules/hosts/nixos/tcan-left/home-gene.nix` for a minimal starting
   point. Also wire basic metrics now, not as an afterthought - copy
   `modules/hosts/nixos/kiosk-entryway/monitoring.nix` (self-contained:
   local `vmagent` scrapes the host's own node-exporter and remote-writes to
   nixnuc's VictoriaMetrics using the existing shared `vmagent_push_pw`
   secret, no per-host secret needed) and import it from `default.nix`.
   Check also whether `nixos-hardware` has a profile for the exact board
   (`github:NixOS/nixos-hardware` - module names follow the directory path
   with `/` replaced by `-`, e.g. `aoostar/r1/n100` → `aoostar-r1-n100`);
   wire it via `additionalModules` in the `flake.nix` step below (`bigboy`
   already does this for `lenovo-thinkpad-p52`).

7. **Pull the installer's SSH host key** and adopt it as the target's
   permanent one. This is safe because the installer's root is `tmpfs` and
   generates a genuinely fresh key every boot - confirm that before trusting
   it: `ssh root@<installer-ip> "findmnt /"` should show `tmpfs`, and
   `readlink -f /etc/ssh/ssh_host_ed25519_key` should show a plain file, not
   a symlink into `/nix/store`.
   ```bash
   mkdir -p nixos-anywhere-extras-<hostname>/etc/ssh
   ssh root@<installer-ip> "cat /etc/ssh/ssh_host_ed25519_key" > nixos-anywhere-extras-<hostname>/etc/ssh/ssh_host_ed25519_key
   ssh root@<installer-ip> "cat /etc/ssh/ssh_host_ed25519_key.pub" > nixos-anywhere-extras-<hostname>/etc/ssh/ssh_host_ed25519_key.pub
   chmod 600 nixos-anywhere-extras-<hostname>/etc/ssh/ssh_host_ed25519_key
   ```

8. **Derive the age recipient and register it in `.sops.yaml`**:
   ```bash
   nix run nixpkgs#ssh-to-age -- -i nixos-anywhere-extras-<hostname>/etc/ssh/ssh_host_ed25519_key.pub
   ```
   Add a `&system_<hostname>` anchor with that recipient, a `creation_rule`
   for `<hostname>/secrets.yaml$`, and add it to `modules/shared/secrets.yaml`'s
   key group. Then:
   ```bash
   sops updatekeys modules/shared/secrets.yaml
   ```
   Optional but recommended: escrow the private key too, so you don't lose
   the host identity if the disk ever dies (a **blind** `sops set` so the
   value never prints):
   ```bash
   sops set modules/shared/secrets.yaml '["ssh_host_ed25519_key_<hostname>"]' "\"$(cat nixos-anywhere-extras-<hostname>/etc/ssh/ssh_host_ed25519_key)\""
   ```

9. **Create the host's own first `secrets.yaml`** (see Notes for why this
   is plain `sops`, not `sops set`):
   ```bash
   sops modules/hosts/nixos/<hostname>/secrets.yaml
   ```
   If your own machine's key isn't a recipient for this file yet (per-host
   secrets are scoped to just that host's own system key), point `sops` at
   the host's key temporarily instead:
   ```bash
   nix run nixpkgs#ssh-to-age -- -private-key -i nixos-anywhere-extras-<hostname>/etc/ssh/ssh_host_ed25519_key > /tmp/<hostname>-age-key.txt
   SOPS_AGE_KEY_FILE=/tmp/<hostname>-age-key.txt sops modules/hosts/nixos/<hostname>/secrets.yaml
   ```
   **Also seed this same key at `sops.age.keyFile`'s path in `--extra-files`
   before removing the temp copy** - every host's `default.nix` sets
   `sops.age.keyFile = "~/.config/sops/age/keys.txt"`, and
   `sops-install-secrets` treats that path being configured-but-missing as
   a **fatal** activation error even when the `sshKeyPaths` fallback
   (`modules/hosts/nixos/default.nix`) would otherwise succeed on its own -
   confirmed live on pigate's first install attempt: both `setupSecrets`
   and `setupSecretsForUsers` failed outright, silently skipping every
   declared secret including the user's own password hash (console login
   then fails with no password ever having been set). Skipping this step
   is not a smaller, safer default - it's a guaranteed activation failure:
   ```bash
   mkdir -p nixos-anywhere-extras-<hostname>/home/<username>/.config/sops/age
   cp /tmp/<hostname>-age-key.txt nixos-anywhere-extras-<hostname>/home/<username>/.config/sops/age/keys.txt
   chmod 600 nixos-anywhere-extras-<hostname>/home/<username>/.config/sops/age/keys.txt
   rm /tmp/<hostname>-age-key.txt
   ```
   **This creates a second problem you must also fix**: `--extra-files`
   copies run as root, early, before NixOS's own home-directory creation -
   so `/home/<username>`, `.config`, `.config/sops`, and `.config/sops/age`
   all get created as root:root in the process. Normal home-directory
   creation does not fix ownership of a directory that already exists, so
   this breaks anything the user writes under `~/.config` afterward (atuin,
   etc.) with `Permission denied`. Confirmed live on pigate - and confirmed
   that a `systemd.tmpfiles.rules` `z` fix does **not** work around it:
   `systemd-tmpfiles` has a hardcoded "unsafe path transition" refusal (a
   gene-owned parent directory with a root-owned child looks like a
   symlink-attack vector) with no override flag, so the rule just silently
   never applies - don't waste time on that approach, it was tried and
   confirmed to do nothing:
   ```
   Detected unsafe path transition /home/gene (owned by gene) -> /home/gene/.config (owned by root) during canonicalization...
   ```
   The actual fix is a one-time manual chown after first boot, once SSH
   access works:
   ```bash
   ssh <username>@<hostname> "sudo chown -R ${username}:users /home/${username}/.config"
   ```
   (This is a different root cause than `kiosk-gene-desk/persistence.nix`'s
   own similar-looking comments about impermanence's directory creation
   racing the same way - that one's tmpfiles-based fix evidently avoids
   triggering this specific refusal, perhaps because impermanence's bind-
   mount setup doesn't produce the same user-owned-parent/root-owned-child
   mismatch. Don't assume tmpfiles rules are a working mitigation for this
   exact failure mode just because that file uses them for something
   superficially similar.)

10. **Register authorized SSH keys** for your user. `private-flake` is a
   separate, private companion repo (already cloned at
   `~/repos/private-flake`) that holds sensitive config this repo never
   commits directly - see the "Private Flake" section of `AGENTS.md`. Add the
   new host to its `modules/nixos/ssh-keys.nix` (`sshKeyHosts.<hostname>`).

11. **Wire the host into `flake.nix`**:
    ```nix
    tcan-left = localLib.mkNixosHost { hostname = "tcan-left"; };
    ```
    And a matching `deploy.nodes.<hostname>` entry with `remoteBuild = true;`
    (see the existing entries for the exact shape), if you want remote deploys.
    For a LAN host, give it a static address or a UniFi DHCP reservation and
    add it to `modules/genebean/data/addresses.nix` in IP order; deploy-rs
    targets that address.

12. **Validate before touching the real hardware:**
    ```bash
    git add modules/hosts/nixos/<hostname> flake.nix .sops.yaml modules/shared/secrets.yaml
    nix build .#nixosConfigurations.<hostname>.config.system.build.toplevel --no-link --print-out-paths
    ```
    If you edited `private-flake` (step 10), point `flake.nix`'s
    `private-flake.url` at `"path:/home/gene/repos/private-flake"`
    temporarily and `nix flake lock --update-input private-flake` - keep
    this in place through the actual install and verification (step 15),
    not just until the branch is pushed. Only once the host is up and
    verified working: merge `private-flake`'s PR, revert `flake.nix`'s
    `private-flake.url` back to
    `"git+https://git.home.technicalissues.us/genebean/private-flake"`
    (private-flake is hosted on Forgejo, not GitHub), re-lock
    against that real merged commit, and open `dots`'s own PR.

13. **Pre-authorize a key** so install doesn't need password auth -
    `nixos-anywhere`'s own SSH calls are non-interactive and can't satisfy a
    password prompt. Two ways to do this; either works:
    - **Simpler, confirmed working (pigate)**: run `ssh-copy-id
      root@<installer-ip>` yourself, interactively, typing the console
      password from step 2 when prompted. Puts your own public key on the
      installer, so `nixos-anywhere` needs no `-i` flag at all - it just
      uses your normal SSH identity.
    - **Throwaway key** (if `ssh-copy-id` isn't available, or you'd just
      rather generate a disposable one):
      `<console-password>` is the root password from step 2:
      ```bash
      ssh-keygen -t ed25519 -N "" -C "bootstrap" -f /tmp/bootstrap-key
      SSHPASS='<console-password>' sshpass -e ssh root@<installer-ip> \
        "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys" < /tmp/bootstrap-key.pub
      ```

14. **Install.** Make sure no earlier attempt against this same host is still
    running in the background first (see Notes) - then:
    ```bash
    nix run github:nix-community/nixos-anywhere -- \
      --flake .#<hostname> \
      --extra-files ./nixos-anywhere-extras-<hostname> \
      --phases disko,install,reboot \
      root@<installer-ip>
    ```
    Add `-i /tmp/bootstrap-key` only if you went the throwaway-key route
    above.

15. **Verify**: SSH in as your normal user once it reboots, confirm
    `systemctl status tailscaled-autoconnect`, and that `tailscale status`
    shows the new node.

16. **Deploy via `deploy-rs` going forward**:
    ```bash
    deploy .#<hostname> --dry-activate --skip-checks
    deploy .#<hostname> --skip-checks
    ```
    For `pigate`, `kiosk-gene-desk` or `kiosk-entryway`, run
    `nix run .#cache-host -- <hostname>` first, every time - see
    [Pre-seeding the Attic cache](#pre-seeding-the-attic-cache-cache-host).

##### Notes

- **`sops set` cannot bootstrap a brand-new file** - confirmed twice (the
  file genuinely absent, and an empty `{}` stub both fail: `Error reading
  file: ... no such file or directory` / `sops metadata not found`). Plain
  `sops <file>` (edit mode, no subcommand) does create one: on a
  nonexistent path it opens `$EDITOR` on an empty temp document and
  encrypts whatever's saved, resolving recipients from `.sops.yaml`'s
  `creation_rule` same as any other file. No interactive terminal needed
  either - point `$EDITOR` at a script that writes to the path it's given
  (`$1`) and it works non-interactively.
- **Custom ISO + `root`, not the stock installer.** The ISO above is built
  from `nixos-images`' `image-installer` module - the same media every time,
  with whatever kernel modules the target needs already baked in. It logs in
  as `root`, not `nixos` (the stock installer's account).
- **Why not `nixos-anywhere`'s default kexec bootstrap.** Its default is to
  `kexec` from whatever's running into its own bundled image, so you'd never
  need to pre-build/flash anything - but on this specific hardware (MacPro6,1)
  `kexec` itself hung mid-transition, twice, rather than completing the
  handoff (a known class of issue with some Mac EFI implementations - if a
  kexec'd target doesn't come back within roughly a minute, treat it as hung,
  not slow: check the display, power-cycle, start over). Separately, its
  bundled image doesn't carry the bcachefs module, and even a custom `--kexec`
  image gets silently skipped on a retry unless you also pass `--force-kexec`
  (`nixos-anywhere` assumes "already in a compatible installer" means "don't
  bother re-kexec'ing"). Booting the real target image directly over USB
  sidesteps both problems. If you'd rather use kexec anyway (faster when it
  works): build with `pkgs/bcachefs-kexec-installer` instead, pass `--kexec
  ./result/....tar.gz --force-kexec`, and keep the default
  `kexec,disko,install,reboot` phases. `--kexec` also accepts an `http(s)://`
  URL - the target fetches it itself via `wget`, so hosting one on a
  LAN-reachable nginx avoids re-uploading a large file every time.
- **The installer's SSH host key is genuinely fresh per boot.** Its root is
  `tmpfs` (verify with `findmnt /`), and `nixos-images`/the stock installer
  both generate a new `ssh_host_ed25519_key` every boot. Confirm it's really
  fresh (not baked into the image) before adopting it: mtime should match
  your session, and `readlink -f /etc/ssh/ssh_host_ed25519_key` should show a
  plain file, not a symlink into `/nix/store`. Once confirmed, this is why
  step 6/7 works without generating a separate key - that's why
  `nixos-anywhere --extra-files` seeding it to `/etc/ssh/ssh_host_ed25519_key`
  gives the fleet-wide `sops.age.sshKeyPaths` default
  (`modules/hosts/nixos/default.nix`) something to decrypt secrets with from
  the very first boot, no two-phase post-install dance needed. This only
  applies to a normal persistent-root host - `kiosk-gene-desk` (wipe-every-boot
  impermanence) has a separate, already-solved version of this problem; see
  `scripts/prep-install-bootstrap.sh`.
- **`--env-password` (`sshpass -e ssh-copy-id`) is unreliable in practice** -
  confirmed repeatedly looping `Permission denied` / `Too many authentication
  failures` even with the right password, on an install where a plain
  `sshpass -e ssh` with that same password worked fine moments earlier. Step
  12/13's pre-authorized-key approach avoids `ssh-copy-id` entirely.
- **Never run two `nixos-anywhere` attempts against the same target at
  once.** A stale/forgotten background attempt keeps retrying its own auth in
  parallel and can stall the one that's actually working - confirmed: a real
  install's `nix copy` froze solid for several minutes while an orphaned
  duplicate kept failing `ssh-copy-id` against the same host in the
  background. Check `ps aux | grep nixos-anywhere` before assuming a stuck
  install is just slow.
- **A GUI askpass helper** (`genebean.programs.askpass`/`ksshaskpass`) can
  make a plain `ssh`/`sshpass` command (e.g. the inspection steps above) hang
  on a prompt it can't parse non-interactively, instead of using `$SSHPASS`.
  Point `SSH_ASKPASS` at a trivial script rather than disabling askpass
  outright - `SSH_ASKPASS_REQUIRE=never` also disables the legitimate
  password fallback and breaks auth entirely:
  ```bash
  printf '#!/bin/sh\necho "$SSHPASS"\n' > /tmp/askpass.sh && chmod +x /tmp/askpass.sh
  SSHPASS='<password>' SSH_ASKPASS=/tmp/askpass.sh SSH_ASKPASS_REQUIRE=force ssh root@<installer-ip> ...
  ```
- **Always pass `--skip-checks` to `deploy-rs`** when running it from a
  laptop/desktop, not just from `mightymac` as the existing note under
  [Deploying](#deploying) states - its pre-deploy `nix flake check` builds
  **every** node's full closure locally regardless of that node's own
  `remoteBuild` setting, not just the one you're targeting. Forgetting this
  genuinely OOM'd a 14GB-RAM laptop in practice.
- **bcachefs is out-of-tree again** (kernel maintainer conflict, back to a
  DKMS-style module) - `bcachefs-tools` being present doesn't mean the kernel
  can mount one; a stock ISO can `bcachefs format` fine but then fails with
  `mount: unknown filesystem type 'bcachefs'`. `pkgs/bcachefs-installer-iso`'s
  `boot.extraModulePackages = [ config.boot.kernelPackages.bcachefs ];` fixes
  this - referencing `config.boot.kernelPackages` rather than a hardcoded
  version keeps it self-matching whatever kernel the image ships, since
  out-of-tree modules are ABI-locked to one exact kernel build.
- **`disko` always emits `--label=${label}` to `bcachefs format`**, even for
  a single-disk filesystem. An unset (empty-string-default) `label` produces
  a literally empty `--label=` argument, which `bcachefs-tools` rejects with
  `error creating disk path: Invalid argument (os error 22)`. Always set an
  explicit, non-empty `label` on every bcachefs-typed partition (see
  `tcan-left/disk-config.nix`).
