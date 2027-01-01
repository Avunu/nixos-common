# The Nix daemon: caches, store maintenance, and a ceiling on what builds may take.
{
  config,
  lib,
  ...
}:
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
  # Its own module's switch, so that a host can use either.
  determinate = cfg.enable && config.determinate.enable;
in
{
  options.nixosCommon.nix = common.options // {
    determinate = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Run Determinate Nix, set up to evaluate in less memory. It evaluates faster than
          NixOS' Nix and, without these settings, in more memory. false is NixOS' own Nix.
        '';
      };
      evalCores = mkOption {
        type = types.ints.unsigned;
        default = 2;
        description = "Cores one evaluation may use. More take more memory. 0 is all of them.";
      };
      initialHeap = mkOption {
        type = types.nullOr types.str;
        default = "32M";
        description = ''
          The heap an evaluation starts with (`GC_INITIAL_HEAP_SIZE`, a session variable).
          Nix's own is up to 384 MB, and it collects nothing before that is full. null
          leaves it at that.
        '';
      };
    };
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
    background = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Builds yield to everything else: half the usual share of the CPU, and of a disk whose
        scheduler has shares (BFQ), and scratch space in /var/tmp. Where /tmp is in RAM, build
        trees there count against `memoryHigh` and are swapped out to make room for themselves.
      '';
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

  config = lib.mkMerge [
    # Determinate's module is on by itself.
    { determinate.enable = mkDefault (cfg.enable && cfg.determinate.enable); }

    (mkIf cfg.enable (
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

        (mkIf determinate {
          nix.settings.eval-cores = mkDefault cfg.determinate.evalCores;
          environment = {
            sessionVariables = mkIf (cfg.determinate.initialHeap != null) {
              GC_INITIAL_HEAP_SIZE = mkDefault cfg.determinate.initialHeap;
            };
            # Its daemon collects garbage on its own terms. `gc` above decides that here.
            etc."determinate/config.json".text = mkDefault (
              builtins.toJSON { garbageCollector.strategy = "disabled"; }
            );
          };
          # Its daemon writes /etc/nix/nix.conf, which includes these settings, when it starts. Left
          # to the socket, the first command on a new machine finds no caches and no limits.
          systemd.services.nix-daemon.wantedBy = [ "multi-user.target" ];
          # Its module points `nixpkgs` at a weekly tarball of its own, at priority 750, which beats
          # NixOS' pin to the source this system was built from.
          nix.registry.nixpkgs.to = mkIf config.nixpkgs.flake.setFlakeRegistry (
            lib.mkOverride 500 {
              type = "path";
              path = config.nixpkgs.flake.source;
            }
          );
        })

        # The same entry of Determinate's, put back to what the global registry says.
        (mkIf (determinate && cfg.pinNixpkgs == "none") {
          nix.registry.nixpkgs.to = lib.mkOverride 500 {
            type = "github";
            owner = "NixOS";
            repo = "nixpkgs";
            ref = "nixpkgs-unstable";
          };
        })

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

        (mkIf cfg.background {
          systemd.services.nix-daemon = {
            environment.TMPDIR = mkDefault "/var/tmp";
            serviceConfig = {
              CPUWeight = mkDefault 50;
              IOWeight = mkDefault 50;
            };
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
    ))
  ];
}
