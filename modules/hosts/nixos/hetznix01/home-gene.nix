{
  home.stateVersion = "24.05";

  genebean = {
    programs.nh.clean.enable = true;

    services = {
      restic.enable = true;

      tailscale = {
        advertiseExitNode = true;
        useRoutingFeatures = "both";
      };
    };
  };
}
