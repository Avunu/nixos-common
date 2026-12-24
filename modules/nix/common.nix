# The Nix settings NixOS and macOS share. Each platform's module says where they go.
{ lib }:
let
  inherit (lib) mkOption types;

  caches = {
    nixCommunity = {
      url = "https://nix-community.cachix.org?priority=41";
      key = "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=";
    };
    numtide = {
      url = "https://numtide.cachix.org?priority=42";
      key = "numtide.cachix.org-1:2ps1kLBUWjxIneOy1Ik6cQjb41X0iXVXeHigGmycPPE=";
    };
  };
in
{
  options = {
    enable = lib.mkEnableOption "the shared Nix settings";
    caches = {
      nixCommunity = mkOption {
        type = types.bool;
        default = true;
        description = "Use nix-community's binary cache.";
      };
      numtide = mkOption {
        type = types.bool;
        default = false;
        description = "Use numtide's binary cache.";
      };
    };
    keepBuildInputs = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Keep outputs and derivations through garbage collection, so a dev shell
        untouched for a while does not rebuild. For machines people develop on.
      '';
    };
    trustedUsers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "@wheel" ];
      description = ''
        Users the daemon trusts, besides root. A trusted user can hand it
        arbitrary store paths, which makes them root in all but name.
      '';
    };
  };

  settings =
    cfg:
    let
      enabled = lib.attrValues (lib.filterAttrs (name: _: cfg.caches.${name}) caches);
    in
    {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      extra-substituters = map (c: c.url) enabled;
      extra-trusted-public-keys = map (c: c.key) enabled;
      trusted-users = lib.unique ([ "root" ] ++ cfg.trustedUsers);
    }
    // lib.optionalAttrs cfg.keepBuildInputs {
      keep-derivations = true;
      keep-outputs = true;
    };
}
