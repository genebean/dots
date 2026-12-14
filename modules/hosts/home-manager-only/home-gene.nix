{ pkgs, ... }:
{
  # Settings just for personal machines go here

  home.packages = with pkgs; [
    android-tools
    chirp
    scrcpy
    uv
  ];
}
