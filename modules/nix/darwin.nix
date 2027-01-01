# The same settings on a Mac, where the Determinate installer owns Nix: nix-darwin must
# leave it alone, and settings go to /etc/nix/nix.custom.conf through Determinate's module,
# which flake.nix imports beside this one.
{ config, lib, ... }:
let
  common = import ./common.nix { inherit lib; };
  cfg = config.nixosCommon.nix;
in
{
  options.nixosCommon.nix = common.options;

  config = lib.mkMerge [
    # Determinate's module is on by itself.
    { determinateNix.enable = lib.mkDefault cfg.enable; }
    (lib.mkIf cfg.enable {
      nix.enable = false;
      determinateNix.customSettings = common.settings cfg;
    })
  ];
}
