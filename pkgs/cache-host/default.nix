# cache-host: make sure a NixOS host's full deploy closure is in the
# self-hosted Attic cache BEFORE deploying it, without depending on CI.
#
# Why this exists: hosts like pigate (Raspberry Pi 4, SD card) should never
# compile anything themselves. They pull everything from Attic with a
# read-only token. CI usually pushes the system closure first, but it only
# runs on pull requests and a weekly sweep, and it does not build the
# deploy-rs activation closure (`deploy.nodes.<host>.profiles.system.path`)
# at all (the deploy-rs binary inside it is nixpkgs' cached build, so only
# the small wrapper script can be missing). If anything is missing, `deploy-rs` silently builds it on the
# target host. This command closes that gap from the workstation.
#
# What it does, in order:
#   1. Evaluates the host's deploy-rs profile path (toplevel + activate-rs).
#   2. Asks Attic whether that exact path is already cached. If so, done.
#   3. (--check stops here: read-only, builds and pushes nothing.)
#   4. Builds it. If the host's architecture differs from this machine's
#      (e.g. aarch64 pigate from an x86_64 workstation), the build runs on
#      the remote builder's own store over SSH, as the invoking user - the
#      builder never needs a key from the target host.
#   5. Copies the result here (letting this machine substitute from caches
#      wherever possible instead of downloading from the builder).
#   6. `attic push`es it with this user's own Attic credentials.
#   7. Re-checks the cache and says so.
#   8. Runs `nix store gc` so the closure it just pulled in (several GB for an
#      aarch64 host) does not pile up on this machine. Nothing roots those
#      paths, so the GC removes them; it never touches profile generations or
#      anything a GC root keeps alive. Skip with --no-gc.
#
# Requires `nix` on PATH (deliberately not pinned here: the invoking user's
# nix already has their netrc/substituter config for Attic).
{ pkgs }:
pkgs.writeShellApplication {
  name = "cache-host";
  runtimeInputs = [
    pkgs.attic-client
    pkgs.git
    pkgs.openssh
  ];
  text = builtins.readFile ./cache-host.sh;
}
