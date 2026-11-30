{
  config,
  username,
  ...
}:
{
  sops.age.keyFile = "/Users/${username}/Library/Application Support/sops/age/keys.txt";

  # Auth for the self-hosted Attic cache (genebean/dots#677) - the
  # substituter URL/key live in modules/genebean/data/nix-caches.nix like
  # every other cache. The secret is decrypted here because only the
  # home-manager sops module is imported on darwin, not nix-darwin's.
  # The netrc-file below covers nix commands run as this (trusted) user;
  # ./default.nix points the system-level netrc-file at this same secret
  # for root clients (sudo darwin-rebuild), which never read this nix.conf.
  sops.secrets."attic-netrc".sopsFile = ../../shared/secrets.yaml;

  nix = {
    # nix-auth (`nix-auth login ...`) keeps its tokens in this separate,
    # unmanaged file and needs nix.conf to !include it. nix.conf itself is
    # a read-only store symlink, so nix-auth can't add the line on its own.
    extraOptions = "!include access-tokens.conf";
    settings.netrc-file = config.sops.secrets."attic-netrc".path;
  };

  # Takes over from the previous sops-managed nix.conf symlink.
  xdg.configFile."nix/nix.conf".force = true;
}
