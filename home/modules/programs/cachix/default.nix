_:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.cachix;
in
{
  config = lib.mkIf cfg.enable {
    home.packages = [ pkgs.cachix ];

    # Auth token for `cachix push nia-nix`. Edit it with `sops secrets/cachix.yaml`
    # (key: cachix_auth_token); the age key is ~/.config/sops/age/keys.txt. The CLI
    # reads its token from cachix.dhall, which is rendered from the secret at
    # activation so the token never enters the store.
    sops = {
      age.keyFile = "${config.xdg.configHome}/sops/age/keys.txt";
      secrets.cachix_auth_token.sopsFile = ../../../../secrets/cachix.yaml;
      templates."cachix.dhall" = {
        path = "${config.xdg.configHome}/cachix/cachix.dhall";
        content = ''
          { authToken = "${config.sops.placeholder.cachix_auth_token}"
          , hostname = "https://cachix.org"
          , binaryCaches = [] : List { name : Text, secretKey : Text }
          }
        '';
      };
    };
  };
}
