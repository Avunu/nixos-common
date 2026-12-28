# The Nix settings NixOS and macOS share. Each platform's module says where they go.
{ lib }:
let
  inherit (lib) mkOption types;

  caches = {
    nixCommunity = [
      {
        url = "https://nix-community.cachix.org?priority=41";
        key = "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=";
      }
    ];
    numtide = [
      {
        url = "https://numtide.cachix.org?priority=42";
        key = "numtide.cachix.org-1:2ps1kLBUWjxIneOy1Ik6cQjb41X0iXVXeHigGmycPPE=";
      }
    ];
    # A flake's own nixConfig is ignored for a user the daemon does not trust, so a machine
    # that opens these repositories' dev shells has to name their caches itself. All public.
    avunu =
      lib.mapAttrsToList
        (name: key: {
          url = "https://cache.avunu.io/${name}?priority=43";
          key = "${name}-1:${key}";
        })
        {
          frappe-nix = "WikM9ST0YCWnD13Ex8hnYe0Y8xJbhVmiZ/qfqezZad4=";
          nix-devops = "yB/UIHsKLQXLTkDUo+pIbsDj1R9gpKsjqVpR7ZHu1gE=";
          nixos-common = "LcV+enlo0uS5ZIM6/1ffpgc3+T6AN8v9UOFa4YK4fdI=";
          odoo-nix = "WTRUJiAGsQUDQiq7fO01e69NXowa6Wk2kdkUeTD1Zjw=";
          rakazo-nix = "h7jUJ9CKPLIIM2Nxu/1dWVzXRx7s9fahAbPB1OnJd6c=";
          wordpress-nix = "EToVf3ThLFVzlmNra8y1RvxkDG3yiTdnEZYtIiyUe+E=";
        }
      ++ [
        # devenv's own tools, which those dev shells are made with.
        {
          url = "https://devenv.cachix.org?priority=44";
          key = "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw=";
        }
      ];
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
      avunu = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Use the binary caches of Avunu's projects (cache.avunu.io) and devenv's. For
          machines that open their dev shells.
        '';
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
      enabled = lib.concatLists (lib.attrValues (lib.filterAttrs (name: _: cfg.caches.${name}) caches));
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
