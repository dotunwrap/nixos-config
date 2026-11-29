_:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.programming.python;
in
{
  config = lib.mkIf cfg.enable {
    home.packages = with pkgs; [
      python3
      uv
      ruff
    ];
  };
}
