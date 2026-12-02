inputs:
{ lib, pkgs, ... }@default:
lib.recursiveUpdate {
  activeBundles = [
    "development"
    "niri"
    "gaming"
  ];

  themes.everforest = {
    enable = true;
    flavor = "hard";
  };
  stylix.image = ../../assets/wallpapers/bubbles.jpg;

  # Pi loads the harness from this checkout (edits apply on /reload) instead of the pinned store
  # package. Per host: the other hosts have no checkout.
  programs.pi.harness.devPath = "/home/nia/Code/pi-harness-config";

  home.stateVersion = "24.11";
} (import ./shared/nia inputs default)
