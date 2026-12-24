# A program on a virtual console instead of a login prompt: a monitor on a machine nobody
# logs in to at the screen, or an installer that starts at boot.
#
# It is a service that owns the console, the way a display manager does, and not something
# started from a login shell: `systemctl status` finds it, and there is no login behind it.
#
# Not for a graphical session. That needs a seat, and so a PAM session of its own: greetd,
# or services.cage.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  inherit (lib)
    mkDefault
    mkIf
    mkOption
    types
    ;
  cfg = config.nixosCommon.console;
  tty = "tty${toString cfg.tty}";
  # What would put a login prompt there: getty, and kmscon where that replaces it.
  logins = [ "getty@${tty}" ] ++ lib.optional config.services.kmscon.enable "kmsconvt@${tty}";
in
{
  options.nixosCommon.console = {
    enable = lib.mkEnableOption "a program on a virtual console instead of a login prompt";
    monitor = lib.mkEnableOption ''
      btop as that program, without privileges: a console that asks for no
      password can look, and not signal or renice anything
    '';
    command = mkOption {
      type = types.listOf types.str;
      example = [
        "/path/to/program"
        "--flag"
      ];
      description = "The program and its arguments.";
    };
    name = mkOption {
      type = types.str;
      default = "console-program";
      description = "The service's name, for `systemctl` and `journalctl`.";
    };
    description = mkOption {
      type = types.str;
      default = "The program on ${tty}";
      defaultText = "The program on ttyN";
      description = "The service's description.";
    };
    tty = mkOption {
      type = types.ints.between 1 63;
      default = 1;
      description = ''
        The virtual console. The others keep their login prompts, and
        `systemctl start getty@ttyN` puts one back here until the next boot.
      '';
    };
    root = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Run it as root. Whoever is at the screen is then root, as far as the
        program lets them. Off, it gets a user of its own, whose home is
        /var/lib/<name>.
      '';
    };
    once = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Run it once per boot, and leave what it printed on the screen. A switch
        does not run it again. Off, it is started again whenever it ends.
      '';
    };
    stderr = mkOption {
      type = types.enum [
        "journal"
        "tty"
      ];
      default = "journal";
      description = ''
        Where its errors go. In the journal they do not paint over its display.
        "tty" is for a program that draws on stderr, as gum does.
      '';
    };
    quietKernel = mkOption {
      type = types.bool;
      default = false;
      description = "Keep kernel messages, except panics, off the consoles once it starts.";
    };
    path = mkOption {
      type = types.listOf types.package;
      default = [ ];
      description = "Packages on its PATH.";
    };
  };

  config = lib.mkMerge [
    (mkIf cfg.monitor {
      nixosCommon.console = {
        enable = mkDefault true;
        name = mkDefault "btop-console";
        description = mkDefault "btop on the ${tty} console";
        # --tty: a kernel console has 16 colours and no braille.
        command = mkDefault [
          (lib.getExe pkgs.btop)
          "--tty"
        ];
      };
    })

    (mkIf cfg.enable {
      systemd.services = {
        # getty.target starts this at every switch, which would take the console back.
        "autovt@${tty}".enable = false;
        "kmsconvt@${tty}" = mkIf config.services.kmscon.enable { enable = false; };

        ${cfg.name} = {
          inherit (cfg) description path;
          wantedBy = [ "multi-user.target" ];
          after = [ "systemd-user-sessions.service" ] ++ map (unit: "${unit}.service") logins;
          conflicts = map (unit: "${unit}.service") logins;
          # A login would have set these.
          environment = {
            TERM = mkDefault "linux";
            LANG = mkDefault config.i18n.defaultLocale;
            HOME = mkDefault (if cfg.root then "/root" else "/var/lib/${cfg.name}");
          };
          restartIfChanged = mkIf cfg.once (mkDefault false);
          # Someone quitting it a few times in a row must not leave a dead screen.
          startLimitIntervalSec = mkIf (!cfg.once) 0;
          serviceConfig = {
            # After the rest of boot, so its output is not drawn over the program.
            Type = "idle";
            ExecStart = utils.escapeSystemdExecArgs cfg.command;
            # "+": as root, whoever the program runs as.
            ExecStartPre = mkIf cfg.quietKernel "-+${pkgs.util-linux}/bin/dmesg --console-level 1";
            StandardInput = "tty-force";
            StandardOutput = "tty";
            StandardError = cfg.stderr;
            TTYPath = "/dev/${tty}";
            TTYReset = true;
            TTYVHangup = true;
          }
          // (
            if cfg.once then
              # Still "active" when it has ended, or the next switch would start it again.
              { RemainAfterExit = true; }
            else
              {
                Restart = "always";
                RestartSec = 1;
                TTYVTDisallocate = true;
              }
          )
          // lib.optionalAttrs (!cfg.root) {
            DynamicUser = true;
            StateDirectory = cfg.name;
          };
        };
      };
    })
  ];
}
