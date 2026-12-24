# Developer tools, direnv, and what unpatched binaries need to run.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkDefault mkOption types;
  common = import ./common.nix { inherit lib pkgs; };
  cfg = config.nixosCommon.devTools;
in
{
  options.nixosCommon.devTools = common.options // {
    nixLd = mkOption {
      type = types.bool;
      default = true;
      description = "Let dynamically linked binaries not built for NixOS run (nix-ld).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = common.packages cfg ++ [
      pkgs.nixos-container
      pkgs.tzdata
    ];
    programs = {
      direnv = {
        enable = mkDefault true;
        enableBashIntegration = mkDefault true;
        inherit (common) direnvrcExtra;
        nix-direnv.enable = mkDefault true;
        # Keeps the garbage collector off environments in use, and drops the stale ones.
        angrr = {
          enable = mkDefault true;
          autoUse = mkDefault true;
        };
      };
      git.enable = mkDefault true;
      nix-ld.enable = mkDefault cfg.nixLd;
    };
  };
}
