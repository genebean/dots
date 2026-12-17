{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.genebean.programs.mcp-nixos;
in
{
  options.genebean.programs.mcp-nixos = {
    enable = lib.mkEnableOption "mcp-nixos MCP server for NixOS/Home Manager/nix-darwin";
  };

  config = lib.mkIf cfg.enable {
    # On the old 26.05 channel this had to come from nixpkgs-unstable,
    # because 26.05's mcp-nixos 2.4.3 failed to build on CI: its dependency
    # chain (-> fastmcp -> py-key-value-aio -> duckdb -> pyarrow ->
    # arrow-cpp -> thrift) failed because thrift's bundled Catch2 test suite
    # doesn't compile against mightymac's newer Apple SDK libc++, and
    # mcp-nixos's own test suite has an unrelated flaky assertion against a
    # randomly-picked /nix/store file. The pinned 26.11 channel ships
    # mcp-nixos 3.0.2, identical to unstable's, so the plain channel package
    # is used now. If CI shows that build failing again, restore the pin:
    #   (import inputs.nixpkgs-unstable { inherit (pkgs.stdenv.hostPlatform) system; }).mcp-nixos
    # (and re-add `inputs` to this module's arguments).
    home.packages = [ pkgs.mcp-nixos ];
  };
}
