{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  # genebean.devTools.enable (modules/genebean/home/dev-tools.nix) - off on
  # the kiosks, which can't spare gigabytes of toolchains on their disks.
  devTools = config.genebean.devTools.enable;
in
{
  genebean = {
    programs = {
      atuin-client.enable = true;
      bat.enable = true;
      claude-code.enable = devTools;
      diff.enable = true;
      git.enable = true;
      mcp-nixos.enable = devTools;
      nh.enable = true;
      nixdiff.enable = true;
      powershell.enable = devTools;
      sops.enable = true;
      tea.enable = devTools;
      tmux.enable = true;
      vim.enable = true;
    };
    services = {
      # mkDefault so DMZ-facing hosts (e.g. pigate) can cleanly opt out with
      # a plain `enable = false` instead of needing lib.mkForce.
      tailscale.enable = lib.mkDefault true;
    };
  };

  home = {
    packages =
      with pkgs;
      [
        btop
        cheat
        # dogdns # seems this is now unmaintained :(
        doggo
        dos2unix
        duf
        dust
        (fastfetch.override { enlightenmentSupport = false; })
        fd
        f2
        glow
        gotop
        htop
        jq
        minicom
        mtr
        nix-zsh-completions
        nvd
        rename
        tldr
        tree
        trippy
        vimv
        watch
        wget
        yq-go
      ]
      # Development tooling - see the devTools binding at the top.
      ++ lib.optionals devTools [
        attic-client
        awscli2
        # Stable has beads (1.0.3), but it's too far behind - meaningful work
        # has landed upstream since stable's version was cut. Pull from
        # unstable (1.3.1 at time of writing) instead.
        (import inputs.nixpkgs-unstable { inherit (pkgs.stdenv.hostPlatform) system; }).beads
        bundix
        cargo
        deadnix
        glab
        httpie
        inputs.nix-auth.packages.${stdenv.hostPlatform.system}.default
        lazydocker
        lazygit
        lua-language-server
        nak
        nil
        nix-search
        nixfmt-tree
        nodejs
        nurl
        onefetch
        pre-commit
        puppet-lint
        ruby
        ruff
        statix
        subversion
      ];
    sessionVariables = {
      CLICLOLOR = 1;
      PAGER = "less";
    };
  };
  programs = {
    bottom.enable = true;
    broot.enable = true;
    direnv = {
      enable = true;
      enableZshIntegration = true;
      nix-direnv.enable = true;
    };
    eza.enable = true;
    fzf = {
      enable = true;
      # Atuin (genebean.programs.atuin-client, enabled above) owns Ctrl-R.
      # It always did - its zsh integration is sourced after fzf's - but
      # home-manager 26.11 now warns when both bind it. Empty command keeps
      # fzf's other widgets (Ctrl-T, Alt-C) and drops only its history one.
      historyWidget.command = "";
    };
    genebean-neovim.enable = devTools;
    gh.enable = devTools;
    irssi.enable = true;
    jq.enable = true;
    ripgrep.enable = true;
    zellij = {
      enable = true;
      enableZshIntegration = false;
    };
  }; # end programs
}
