{
  home.stateVersion = "26.05";

  genebean = {
    programs.nh = {
      clean.enable = true;
      # No checkout of this repo lives on pigate - it is deployed with
      # deploy-rs from a workstation - so export no NH_FLAKE rather than one
      # pointing at a directory that does not exist. nh clean never reads it.
      flake = null;
    };

    # pigate is a DMZ bastion: no VPN/mesh overlay, by design - bridging it
    # into the tailnet would defeat the point of segmenting it out. The
    # fleet-wide default (modules/shared/home/general/default.nix) is now
    # lib.mkDefault true, so this plain override is enough, no lib.mkForce
    # needed. genebean.services.dnclient.enable (Nebula) is left unset -
    # its own default is already false.
    services.tailscale.enable = false;
  };
}
