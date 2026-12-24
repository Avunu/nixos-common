# The Nix daemon: caches, store maintenance, and a ceiling on what builds may take.
{ config, lib, ... }:
let
  inherit (lib)
    mkDefault
    mkIf
    mkOption
    types
    ;
  common = import ./common.nix { inherit lib; };
  cfg = config.nixosCommon.nix;
  gcOptions = config.nix.gc.options;
in
{
  options.nixosCommon.nix = common.options // {
    gc = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Collect garbage weekly.";
      };
      keepDays = mkOption {
        type = types.ints.positive;
        default = 7;
        description = "Days a generation is kept.";
      };
    };
    memoryHigh = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "40%";
      description = ''
        The memory the daemon and its builds may use before they are throttled.
        It slows a build and never fails one. A desktop wants it low, so builds
        yield to the session; a build machine only needs room left for sshd.
      '';
    };
    pinNixpkgs = mkOption {
      type = types.enum [
        "source"
        "github"
        "none"
      ];
      default = "source";
      description = ''
        What `nixpkgs#foo` and `<nixpkgs>` mean. "source" is NixOS' own: the
        source tree this system was built from, 210 MB of its closure. "github"
        names the same revision on GitHub, for `nixpkgs#foo` only. "none" leaves
        both to the global registry.
      '';
    };
    nixpkgsRev = mkOption {
      type = types.nullOr types.str;
      default = config.system.nixos.revision or null;
      defaultText = lib.literalExpression "config.system.nixos.revision";
      description = "The revision `pinNixpkgs = \"github\"` names.";
    };
  };

  config = mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            # Not an evaluation error otherwise: a nix-gc.service that fails every week,
            # and a disk that quietly fills.
            assertion =
              !config.nix.gc.automatic
              || !(lib.hasInfix "--delete-older-than" gcOptions)
              || builtins.match ".*--delete-older-than [0-9]+d( .*)?" gcOptions != null;
            message = "nix.gc.options (${gcOptions}): --delete-older-than takes whole days written like 14d. Any other unit makes every collection fail.";
          }
        ];

        nix = {
          settings = common.settings cfg // {
            # On a timer below, not inline while someone waits for the build.
            auto-optimise-store = mkDefault false;
            # A cgroup per build: without it `memoryHigh` bounds the daemon and not its builders.
            experimental-features = [
              "nix-command"
              "flakes"
              "cgroups"
            ];
            use-cgroups = mkDefault true;
          };
          optimise = {
            automatic = mkDefault true;
            dates = mkDefault [ "weekly" ];
          };
        };

        # NixOS runs the optimiser only on mains power, so on a laptop the timer fires, the
        # condition fails, and the store is never deduplicated, with nothing to show for it.
        # Empty resets the condition; `false` would mean "only on battery". mkForce, because
        # nixpkgs sets it at normal priority.
        systemd.services.nix-optimise.unitConfig.ConditionACPower = lib.mkForce "";
      }

      (mkIf cfg.gc.enable {
        nix.gc = {
          automatic = mkDefault true;
          dates = mkDefault "weekly";
          options = mkDefault "--delete-older-than ${toString cfg.gc.keepDays}d";
          # NixOS spreads the optimiser and not this, so after a missed week both would
          # start in the same second of the next boot.
          randomizedDelaySec = mkDefault "45min";
        };
      })

      (mkIf (cfg.memoryHigh != null) {
        systemd.services.nix-daemon.serviceConfig = {
          MemoryHigh = mkDefault cfg.memoryHigh;
          # Under real thrashing, kill the build and not whatever else is running. Scoped to
          # this unit: the daemon is socket-activated and comes straight back.
          ManagedOOMMemoryPressure = mkDefault "kill";
          ManagedOOMMemoryPressureLimit = mkDefault "80%";
        };
      })

      (mkIf (cfg.pinNixpkgs != "source") {
        nixpkgs.flake = {
          setFlakeRegistry = mkDefault false;
          setNixPath = mkDefault false;
        };
      })

      (mkIf (cfg.pinNixpkgs == "github") {
        nix.registry.nixpkgs.to = {
          type = "github";
          owner = "NixOS";
          repo = "nixpkgs";
        }
        // lib.optionalAttrs (cfg.nixpkgsRev != null) { rev = cfg.nixpkgsRev; };
      })
    ]
  );
}
