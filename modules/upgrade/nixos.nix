# `system-upgrade`, and the timer that runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkDefault mkOption types;
  cfg = config.nixosCommon.upgrade;
  inherit (cfg) conditions;

  # Holds the run until the machine has been awake for a while. A calendar timer fires the
  # moment it notices a missed run, at boot or resume, which on a laptop is when someone has
  # just sat down. RandomizedDelaySec does not help: after a night asleep it expired hours
  # ago. sleep.target's last deactivation is the last resume, and one still active means
  # "resuming right now". Read again every minute, so a suspend starts the wait over.
  waitUntilSettled = pkgs.writeShellApplication {
    name = "wait-until-settled";
    runtimeInputs = [
      pkgs.coreutils
      config.systemd.package
    ];
    text = ''
      settle=$(( $1 * 60 ))
      while :; do
        now=$(date +%s)
        read -r up _ < /proc/uptime
        since=$(( now - ''${up%.*} ))
        if systemctl -q is-active sleep.target; then
          since=$now
        else
          resumed=$(systemctl show -P InactiveEnterTimestamp --timestamp=unix sleep.target)
          resumed=''${resumed#@}
          if [ -n "$resumed" ] && [ "$resumed" -gt "$since" ] && [ "$resumed" -le "$now" ]; then
            since=$resumed
          fi
        fi
        left=$(( since + settle - now ))
        [ "$left" -gt 0 ] || exit 0
        sleep $(( left < 60 ? left : 60 ))
      done
    '';
  };

  # Only NetworkManager knows whether a connection is metered. Without it there is no answer,
  # so the run goes ahead, and the journal says so; the memory and settle conditions still hold.
  meteredCheck =
    if config.networking.networkmanager.enable then
      ''
        if ${pkgs.networkmanager}/bin/nmcli -g GENERAL.METERED dev show 2>/dev/null | ${pkgs.gnugrep}/bin/grep -qi yes; then
          echo "The connection is metered, skipping this upgrade" >&2
          exit 1
        fi
      ''
    else
      ''
        echo "Not on NetworkManager, so whether the connection is metered is not known: upgrading" >&2
      '';

  # Exit 1 skips the run without failing it. Memory before the wait: a session that is
  # always busy by the end of it would otherwise never upgrade. Metered after, since that is
  # the connection the download will use.
  checkConditions = pkgs.writeShellScript "check-upgrade-conditions" (
    lib.optionalString (conditions.minAvailableMemoryPercent > 0) ''
      total=0 avail=0
      while read -r key value _; do
        case $key in
          MemTotal:) total=$value ;;
          MemAvailable:) avail=$value ;;
        esac
      done < /proc/meminfo
      have=$(( total > 0 ? avail * 100 / total : 100 ))
      if [ "$have" -lt ${toString conditions.minAvailableMemoryPercent} ]; then
        echo "Only $have% of memory available, skipping this upgrade" >&2
        exit 1
      fi
    ''
    + lib.optionalString (conditions.settleMinutes > 0) ''
      # A broken wait should cost the delay, not the upgrade.
      ${lib.getExe waitUntilSettled} ${toString conditions.settleMinutes} || true
    ''
    + lib.optionalString conditions.skipOnMetered meteredCheck
    + "exit 0\n"
  );
in
{
  options.nixosCommon.upgrade = import ./options.nix { inherit lib; } // {
    action = mkOption {
      type = types.enum [
        "switch"
        "boot"
      ];
      default = "switch";
      description = ''
        "switch" activates the new system at once. "boot" leaves it for the next
        reboot, for a machine where nobody is watching an activation go wrong.
        Nothing here reboots.
      '';
    };
    elevate = mkOption {
      type = types.enum [
        "sudo"
        "pkexec"
      ];
      default = "sudo";
      description = "How the command becomes root. pkexec asks in a desktop session.";
    };
    switchWrapper = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        A command, as argv, the activation is run through. The build happens
        before it. For a gate that waits until nothing would be interrupted.
      '';
    };
    schedule = mkOption {
      type = types.str;
      default = "daily";
      description = "When the timer runs, as a systemd calendar expression.";
    };
    conditions = {
      minAvailableMemoryPercent = mkOption {
        type = types.ints.between 0 100;
        default = 0;
        description = "Skip a timed run unless this much RAM is available.";
      };
      settleMinutes = mkOption {
        type = types.ints.unsigned;
        default = 0;
        description = "Hold a timed run until the machine has been awake this long.";
      };
      skipOnMetered = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Skip a timed run on a metered connection. Only NetworkManager can say whether a
          connection is metered: without it the run goes ahead.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !(cfg.automatic && config.system.autoUpgrade.enable);
        message = "nixosCommon.upgrade and system.autoUpgrade are both on, and would race each other. Turn one off.";
      }
    ];

    nixosCommon.upgrade.package = import ./package.nix {
      inherit lib pkgs;
      nix = config.nix.package;
      rebuild = "${config.system.build.nixos-rebuild}/bin/nixos-rebuild";
      inherit (cfg)
        action
        flake
        prelude
        rebuildFlags
        switchWrapper
        updateLock
        ;
      elevate = [ "/run/wrappers/bin/${cfg.elevate}" ];
    };

    environment.systemPackages = [ cfg.package ];

    systemd.services.system-upgrade = lib.mkIf cfg.automatic {
      description = "Upgrade NixOS from ${cfg.flake}";
      # The upgrade is what runs the switch: restarting it would kill it half way.
      restartIfChanged = false;
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      startLimitIntervalSec = 1800;
      startLimitBurst = 5;
      environment.HOME = "/root";
      serviceConfig = {
        Type = "oneshot";
        ExecCondition = checkConditions;
        ExecStart = lib.getExe cfg.package;
        Restart = "on-failure";
        RestartSec = "120s";
        # Unattended, so it is the one that yields.
        CPUWeight = mkDefault 20;
        IOWeight = mkDefault 20;
        MemoryHigh = mkDefault "25%";
        Nice = mkDefault 19;
      };
    };
    systemd.timers.system-upgrade = lib.mkIf cfg.automatic {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = mkDefault cfg.schedule;
        Persistent = true;
      };
    };
  };
}
