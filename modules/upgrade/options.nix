# The options NixOS and macOS share.
{ lib }:
let
  inherit (lib) mkOption types;
in
{
  enable = lib.mkEnableOption "the `system-upgrade` command";
  flake = mkOption {
    type = types.str;
    default = "/etc/nixos";
    example = "github:Avunu/host-example#default";
    description = ''
      The flake this machine is rebuilt from. For a path, `system-upgrade`
      updates its lock and rebuilds when that moves. For anything else the
      repository's own lock is used, and it rebuilds when the revision moves.
    '';
  };
  updateLock = mkOption {
    type = types.bool;
    default = true;
    description = "Whether a flake at a path has its inputs updated first.";
  };
  rebuildFlags = mkOption {
    type = types.listOf types.str;
    default = [ ];
    example = [ "--impure" ];
    description = "Arguments for the rebuild command.";
  };
  prelude = mkOption {
    type = types.lines;
    default = "";
    description = ''
      Shell run at the start of `system-upgrade`, before it reads its
      arguments: for a base that adds subcommands of its own.
    '';
  };
  automatic = mkOption {
    type = types.bool;
    default = true;
    description = "Run it on a schedule as well as by hand.";
  };
  package = mkOption {
    type = types.package;
    readOnly = true;
    description = "The `system-upgrade` command.";
  };
}
