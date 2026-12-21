{
  config,
  inputs,
  lib,
  pkgs,
  genebeanLib,
  username,
  ...
}@args:
let
  # hostname is only a specialArg on NixOS hosts; system only on HM-only hosts
  hostname = args.hostname or "unknown";
  system = args.system or "unknown";
in
{
  programs = {
    oh-my-posh = {
      enable = true;
      enableZshIntegration = true;
      settings = builtins.fromJSON (
        builtins.unsafeDiscardStringContext (
          builtins.readFile (inputs.genebean-omp-themes + "/beanbag.omp.json")
        )
      );
    };

    zsh = {
      enable = true;
      dotDir = config.home.homeDirectory;
      enableCompletion = true;
      autosuggestion.enable = true;
      history.save = 1000000;
      history.size = 1000000;

      initContent = lib.mkMerge [
        # ─── common (all platforms) ─────────────────────────────────────────────
        ''
          [ -f ~/.private-env ] && source ~/.private-env || echo '~/.private-env is missing'

          export GPG_TTY=$(tty)

          # gfr = git fetch rebase on default branch
          gfr() {
            local default_branch
            default_branch=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@')

            if [ -z "$default_branch" ]; then
              echo "Error: Default branch not found. Run 'git remote set-head origin -a' first."
              return 1
            fi

            git fetch origin "$default_branch":"$default_branch" && git rebase "$default_branch"
          }

          # gwc = git worktree clean: remove linked worktrees whose branch is
          # already merged into HEAD (branches are left for gbc to delete).
          # `git worktree remove` runs without --force, so a worktree with
          # uncommitted/untracked files or a lock is left alone and git's own
          # error message is shown.
          gwc() {
            local branch wt_path
            # "+ " marks a branch checked out in another worktree. Protected
            # names are skipped; the current worktree's branch is "* ".
            for branch in $(git branch --merged \
              | command grep -E "^\+" \
              | command grep -vE "^\+\s*(main|master|develop|production|qa)\s*$" \
              | command sed -E 's/^\+ +//'); do
              # Find the worktree that has this branch checked out.
              wt_path=$(git worktree list --porcelain \
                | command awk -v ref="refs/heads/$branch" \
                  '/^worktree /{p=substr($0,10)} $0=="branch "ref{print p}')
              [ -n "$wt_path" ] && git worktree remove "$wt_path"
            done
          }

          gsops() {
            git -c diff.sopsdiffer.textconv="sops --config /dev/null --decrypt" "$@"
          }

          function nv() {
            # Assumes all configs exist in directories named ~/.config/nvim-*
            local config=$(fd --max-depth 1 --glob 'nvim*' ~/.config | fzf --prompt="Neovim Configs > " --height=~50% --layout=reverse --border --exit-0)

            # If I exit fzf without selecting a config, don't open Neovim
            [[ -z $config ]] && echo "No config selected" && return

            # Open Neovim with the selected config
            NVIM_APPNAME=$(basename $config) nvim $*
          }

          # unset oh-my-zsh's gk so that gk can refer to the gitkraken-cli
          unalias gk
        ''
        # ─── Darwin ─────────────────────────────────────────────────────────────
        (lib.mkIf genebeanLib.isDarwin ''
          # Add GPG Suite binaries to the path
          export PATH=/usr/local/MacGPG2/bin:$PATH

          function otpon() {
            osascript -e 'tell application "yubiswitch" to KeyOn'
          }
          function otpoff() {
            osascript -e 'tell application "yubiswitch" to KeyOff'
          }

          # Include Puppet's normal bin folder since it is installed via Homebrew
          export PATH=$PATH:/opt/puppetlabs/bin
          export PATH=$PATH:/opt/puppetlabs/puppet/bin

          # Podman installer pkg for the cli places podman here
          export PATH=/opt/podman/bin:$PATH
        '')
      ];

      oh-my-zsh = {
        enable = true;
        # No "github" plugin: it is deprecated (it targets the legacy hub
        # CLI, which is no longer installed), and gh's zsh completion
        # already comes from programs.gh's package via fpath, so its "gh"
        # replacement would be redundant.
        plugins = [
          "bundler"
          "gem"
          "git"
          "history"
          "kubectl"
          "pip"
          "terraform"
          "vagrant"
          "vscode"
        ]
        # ─── Darwin ─────────────────────────────────────────────────────────
        ++ lib.optionals genebeanLib.isDarwin [ "macos" ];
      };

      shellAliases =
        # ─── common (all platforms) ─────────────────────────────────────────
        {
          bcrr = "bolt command run --run-as root --sudo-password-prompt";
          bcrrs = "bcrr --stream --no-verbose";
          beo = "bundle exec onceover run spec --trace --force";
          biv = "bundle install --path=vendor/bundle";
          bottom = "echo 'To run bottom, the command is btm'";
          ce = "code-exploration";
          cwtfix = ''
            git -C "''${PWD%/.claude/worktrees/*}" worktree repair "$PWD"
          '';
          dots = "cd ~/repos/dots";
          # Delete local branches already merged into HEAD. `git branch` marks the
          # current branch with "*" and branches checked out in another worktree
          # with "+"; both are skipped (a leading "+" would be split by xargs into
          # a bogus branch named "+"). Run gwc first to free worktree branches.
          gbc = ''
            git branch --merged | command grep -vE "^(\*|\+|\s*(main|master|develop|production|qa)\s*$)" | command xargs -n 1 git branch -d
          '';
          gitextract = "git log --pretty=email --patch-with-stat --reverse --full-index --binary --";
          gpge = "gpg2 --encrypt --sign --armor -r ";
          nvdots = "NVIM_APPNAME=nvim-dots nvim";
          nve = "nvdots ~/repos/dots/modules/home-manager/files/nvim/lua";
          pssh = "ssh -o 'UserKnownHostsFile /dev/null' -o 'StrictHostKeyChecking no' -o PubkeyAcceptedKeyTypes=+ssh-rsa -o HostKeyAlgorithms=+ssh-rsa -o KexAlgorithms=+diffie-hellman-group1-sha1 -i ~/.ssh/id_rsa-acceptance";
          sal = "ssh-add -L";
          sshnull = "ssh -o UserKnownHostsFile=/dev/null";
          sz = "source ~/.zshrc";
          trippy = "echo 'To run trippy, the command is trip'";
          usegpg = "killall ssh-agent; export SSH_AUTH_SOCK=$(gpgconf --list-dirs agent-ssh-socket) && gpgconf --launch gpg-agent";
          usessh = "gpgconf --kill gpg-agent";
        }
        # ─── Darwin ───────────────────────────────────────────────────────────
        // lib.optionalAttrs genebeanLib.isDarwin {
          # sudo strips NIX_CONFIG, so accept-flake-config is passed explicitly
          # (also set system-wide, but that only applies after the first switch)
          currentwifi = "networksetup -getairportnetwork en0 |cut -d ':' -f2- | cut -d ' ' -f2-";
          nixup = "sudo darwin-rebuild switch --flake ~/repos/dots --option accept-flake-config true && exec zsh";
          uwgconnect = "networksetup -setairportnetwork en0 SecureWest";
          uwgforget = "networksetup -removepreferredwirelessnetwork en0 SecureWest";
          ykey = "pkill -9 gpg-agent && zsh -ic 'ssh-add -L'; exec zsh";
        }
        # ─── Linux (all Linux) ────────────────────────────────────────────────
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          pbcopy = "wl-copy";
        }
        # ─── NixOS ────────────────────────────────────────────────────────────
        // lib.optionalAttrs genebeanLib.isNixOS {
          nixboot = "sudo nixos-rebuild boot --flake ~/repos/dots --option accept-flake-config true && echo 'Time to reboot!'";
          nixup = "sudo nixos-rebuild switch --flake ~/repos/dots --option accept-flake-config true && exec zsh";
          nixroutes = "cd ~/repos/dots && echo '=== Current Routes ===' && ip route show && ip -6 route show && echo '' && echo '=== New Build Routes ===' && nix eval --json '.#nixosConfigurations.${hostname}.config.systemd.network.networks.\"10-wan\".routes'";
          uwgconnect = "nmcli dev wifi connect SecureWest password";
          uwgforget = "nmcli connection delete SecureWest";
          ykey = "sudo systemctl restart pcscd && sudo pkill -9 gpg-agent && zsh -ic 'ssh-add -L'; exec zsh";
        }
        # ─── HM-only (non-NixOS Linux) ────────────────────────────────────────
        // lib.optionalAttrs genebeanLib.isHMOnly {
          nixup = "nix run --accept-flake-config ~/repos/dots#system-manager -- switch --sudo --nix-option accept-flake-config true --flake ~/repos/dots#${username}-${system} && home-manager switch --flake ~/repos/dots#${username}-${system} --option accept-flake-config true && exec zsh";
        };
    };
  };
}
