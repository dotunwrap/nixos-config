_:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.freecad;

  # The FreeCADMCP addon (RPC server that freecad-mcp drives), from the same release as the
  # server in claude-code/mcp.nix. FreeCAD loads addons from ~/.local/share/FreeCAD/Mod.
  freecadMcp = pkgs.fetchFromGitHub {
    owner = "neka-nat";
    repo = "freecad-mcp";
    rev = "v0.1.33";
    hash = "sha256-WdQmclRIo+WxQqwe8oonG09Q6fFpVkm7Xy8WBgGGXCc=";
  };
in
{
  config = lib.mkIf cfg.enable {
    home.packages = [ pkgs.freecad ];
    home.file.".local/share/FreeCAD/Mod/FreeCADMCP".source = "${freecadMcp}/addon/FreeCADMCP";
  };
}
