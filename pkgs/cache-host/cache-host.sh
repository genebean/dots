# shellcheck shell=bash
# No shebang or `set -euo pipefail` here on purpose: pkgs/cache-host/default.nix
# loads this file with writeShellApplication, which adds both (and also lints
# the script at build time). The directive above lets standalone linting and
# editors treat this file as bash.

usage() {
  cat <<'USAGE'
usage: cache-host <hostname> [options]

Ensure <hostname>'s deploy-rs system closure is in the Attic cache.
Run it from the same checkout you will deploy from.

options:
  --check              only report whether it is cached; build and push nothing
  --no-gc              do not run `nix store gc` after a successful push
  --builder USER@HOST  remote builder for a foreign architecture
                       (default: gene@hetznix02.technicalissues.us)
  --cache NAME         Attic cache, or SERVER:CACHE (default: genebean)
  --attic-url URL      Attic base URL (default: https://attic.home.technicalissues.us)
  --flake REF          flake to read (default: .)

exit status: 0 = cached (or made cached), 1 = not cached (--check), 2 = usage error
USAGE
}

host=""
check_only=0
run_gc=1
builder="gene@hetznix02.technicalissues.us"
cache="genebean"
attic_url="https://attic.home.technicalissues.us"
flake="."

while [ $# -gt 0 ]; do
  case "$1" in
    --check) check_only=1 ;;
    --no-gc) run_gc=0 ;;
    --builder) builder="$2"; shift ;;
    --cache) cache="$2"; shift ;;
    --attic-url) attic_url="$2"; shift ;;
    --flake) flake="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    *)
      if [ -n "$host" ]; then
        echo "only one hostname allowed" >&2; usage >&2; exit 2
      fi
      host="$1"
      ;;
  esac
  shift
done

if [ -z "$host" ]; then
  usage >&2
  exit 2
fi

# "SERVER:CACHE" -> CACHE, for building the binary-cache URL nix queries.
cache_name=$(printf '%s' "$cache" | sed 's/.*://')
store_url="$attic_url/$cache_name"
attr="$flake#deploy.nodes.\"$host\".profiles.system.path"

# The closure's store path depends on every tracked file in the flake, so
# a dirty tree gives a different path than the clean commit you may deploy.
if [ -d "$flake" ] && [ -n "$(git -C "$flake" status --porcelain 2>/dev/null)" ]; then
  echo "warning: $flake has uncommitted changes - the path below is for THIS tree." >&2
  echo "         Deploy from this same tree, or commit first." >&2
fi

echo "Evaluating $host ..."
host_system=$(nix eval --raw "$flake#nixosConfigurations.\"$host\".pkgs.stdenv.hostPlatform.system")
local_system=$(nix eval --raw --impure --expr builtins.currentSystem)
out_path=$(nix eval --raw "$attr.outPath")
echo "  host system : $host_system (this machine: $local_system)"
echo "  deploy path : $out_path"

# Asks the cache over HTTP the same way the target host will, using this
# user's nix netrc config. A path is only "cached" if the cache has the
# activatable closure itself, which means its whole closure was pushed.
#
# --narinfo-cache-negative-ttl 0: nix remembers "not found" answers for
# an hour by default. Without this, a miss recorded before the push is
# replayed afterwards and the post-push verification wrongly fails
# (confirmed live: the cache served the narinfo while nix still said the
# path was not valid).
is_cached() {
  nix path-info --narinfo-cache-negative-ttl 0 --store "$store_url" "$out_path" >/dev/null 2>&1
}

if is_cached; then
  echo "Already in Attic ($store_url) - nothing to do."
  exit 0
fi

if [ "$check_only" = 1 ]; then
  if [ "$host_system" = "$local_system" ]; then
    where="locally"
  else
    where="on $builder"
  fi
  echo "NOT in Attic. A real run would build $where and push to cache '$cache'."
  exit 1
fi

if [ "$host_system" = "$local_system" ]; then
  echo "Building locally ..."
  nix build "$attr" --no-link
else
  echo "Building on $builder (remote store, $host_system) ..."
  # --eval-store auto: evaluate here, but build in the builder's store.
  # nix itself opens this ssh connection as the current user, so the
  # user's ssh agent and config apply - no key lives on the builder or
  # on the target host.
  nix build --eval-store auto --store "ssh-ng://$builder" "$attr" --no-link
  echo "Copying result here (substituting from caches where possible) ..."
  # --no-check-sigs: paths built on the builder carry no signature, and
  # `nix copy` verifies signatures by default even for trusted users
  # (trust only lets you turn the check off). Accepted here by explicit
  # owner decision: the source is our own builder, reached over SSH as
  # this user, so trust rests on that connection instead of a signature.
  # Paths fetched from public caches are still verified by the
  # substituter path (--substitute-on-destination), not by this flag.
  nix copy --no-check-sigs --from "ssh-ng://$builder" --substitute-on-destination "$out_path"
fi

echo "Pushing to Attic cache '$cache' ..."
attic push "$cache" "$out_path"

if ! is_cached; then
  echo "error: push finished but the cache still does not report $out_path" >&2
  exit 1
fi

echo "Done: $host's deploy closure is now in Attic. Deploy with:"
echo "  nix run .#deploy-rs -- .#$host --skip-checks"

# Only after the cache is confirmed to have it: the local copy was only
# ever a staging area for the push. A failed run above exits first and
# skips this, so a retry does not have to download everything again.
if [ "$run_gc" = 1 ]; then
  echo "Cleaning up unreferenced store paths (nix store gc) ..."
  nix store gc
fi
