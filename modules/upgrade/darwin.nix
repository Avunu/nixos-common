# `system-upgrade` on a Mac, and the launchd job that runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.nixosCommon.upgrade;
in
{
  options.nixosCommon.upgrade = import ./options.nix { inherit lib; } // {
    hour = mkOption {
      type = types.ints.between 0 23;
      default = 4;
      description = "The hour the job runs. launchd runs one missed while asleep on wake.";
    };
    user = mkOption {
      type = types.str;
      default = config.system.primaryUser;
      defaultText = lib.literalExpression "config.system.primaryUser";
      description = "Passed as SUDO_USER, which an impure flake reads to know whose Mac it is.";
    };
    nixPackage = mkOption {
      type = types.either types.package types.str;
      # nix-darwin refuses to evaluate nix.package while nix.enable is off, as it is where
      # the Determinate installer owns Nix. pkgs.nix would be the wrong one there: upstream
      # Nix rejects the public keys in Determinate's nix.conf.
      default = if config.nix.enable then config.nix.package else "/nix/var/nix/profiles/default";
      defaultText = lib.literalExpression ''
        if config.nix.enable then config.nix.package else "/nix/var/nix/profiles/default"
      '';
      description = ''
        The Nix the command calls: a package, or a directory with `bin/nix` in it. Defaults to
        the one nix-darwin manages, or else to the one the Determinate installer keeps.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    nixosCommon.upgrade.package = import ./package.nix {
      inherit lib pkgs;
      nix = cfg.nixPackage;
      rebuild = "${config.system.build.darwin-rebuild}/bin/darwin-rebuild";
      inherit (cfg)
        flake
        prelude
        rebuildFlags
        updateLock
        ;
      elevate = [
        "/usr/bin/sudo"
        "--preserve-env=SUDO_USER"
      ];
    };

    environment.systemPackages = [ cfg.package ];

    launchd.daemons.system-upgrade = lib.mkIf cfg.automatic {
      serviceConfig = {
        ProgramArguments = [ (lib.getExe cfg.package) ];
        StartCalendarInterval = [
          {
            Hour = cfg.hour;
            Minute = 0;
          }
        ];
        EnvironmentVariables = {
          HOME = "/var/root";
          SUDO_USER = cfg.user;
        };
        ProcessType = "Background";
        LowPriorityIO = true;
        Nice = 19;
        StandardOutPath = "/var/log/system-upgrade.log";
        StandardErrorPath = "/var/log/system-upgrade.log";
      };
    };
  };
}
