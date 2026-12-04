{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.genebean.programs.claude-code;
  unstablePkgs = import inputs.nixpkgs-unstable {
    inherit (pkgs.stdenv.hostPlatform) system;
    config.allowUnfree = pkgs.config.allowUnfree;
  };
in
{
  options.genebean.programs.claude-code = {
    enable = lib.mkEnableOption "Claude Code AI coding assistant";
  };

  config = lib.mkIf cfg.enable {
    home.packages = lib.mkIf pkgs.stdenv.hostPlatform.isLinux [
      unstablePkgs.claude-code
    ];
  };
}
