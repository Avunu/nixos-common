# The same developer tools on a Mac.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  common = import ./common.nix { inherit lib pkgs; };
  cfg = config.nixosCommon.devTools;
in
{
  options.nixosCommon.devTools = common.options;

  config = lib.mkIf cfg.enable {
    environment.systemPackages = common.packages cfg;
    programs.direnv = {
      enable = lib.mkDefault true;
      inherit (common) direnvrcExtra;
      nix-direnv.enable = lib.mkDefault true;
    };
  };
}
