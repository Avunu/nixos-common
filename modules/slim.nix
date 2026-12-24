# What NixOS enables by default and these machines never use.
#
# `enable` turns the whole set on. Each item is its own option, because every one
# has a machine somewhere with a reason to keep it: a build host's man pages, a
# router's logrotate (Suricata writes real log files).
{
  config,
  lib,
  options,
  ...
}:
let
  inherit (lib)
    mkDefault
    mkIf
    mkOption
    types
    ;
  cfg = config.nixosCommon.slim;

  item =
    description:
    mkOption {
      type = types.bool;
      default = true;
      inherit description;
    };
in
{
  options.nixosCommon.slim = {
    enable = lib.mkEnableOption "the removal of NixOS defaults nothing here uses";

    manual = item ''
      Drop the NixOS manual, which is built on every rebuild, and packages'
      HTML and info documentation. `man configuration.nix` goes with it.
    '';
    manPages = item "Drop man pages.";
    defaultPackages = item ''
      Drop `environment.defaultPackages` (perl, rsync, strace). What needs one
      still gets it as a dependency.
    '';
    logrotate = item ''
      Drop logrotate, which wakes hourly for two login records that take years
      to fill. Anything that writes real files to /var/log needs it back.
    '';
    swraid = item "Drop mdadm and its initrd parts.";
    filesystems = item ''
      Drop drivers and tools for filesystems that are not mounted. NixOS adds
      the mounted ones itself, at a higher priority.
    '';
    locales = item ''
      Build the locale archive for C.UTF-8 and the system's own locale, not all
      of them (222 MB). Costs one local build per glibc bump.
    '';
    journalMaxUse = mkOption {
      type = types.nullOr types.str;
      default = "512M";
      description = ''
        The journal's size cap. journald's own is 10% of the filesystem, up to
        4 GB. null leaves it.
      '';
    };
  };

  config = mkIf cfg.enable (
    lib.mkMerge [
      (mkIf cfg.manual {
        documentation = {
          doc.enable = mkDefault false;
          info.enable = mkDefault false;
          nixos.enable = mkDefault false;
        };
      })
      (mkIf cfg.manPages { documentation.man.enable = mkDefault false; })
      (mkIf (cfg.manual && cfg.manPages) { documentation.enable = mkDefault false; })
      (mkIf cfg.defaultPackages { environment.defaultPackages = mkDefault [ ]; })
      (mkIf cfg.logrotate { services.logrotate.enable = mkDefault false; })
      (mkIf cfg.swraid { boot.swraid.enable = mkDefault false; })
      (mkIf cfg.filesystems {
        boot.supportedFilesystems = lib.genAttrs [
          "btrfs"
          "cifs"
          "ext3"
          "f2fs"
          "ntfs"
          "ntfs3"
          "xfs"
          "zfs"
        ] (_: mkDefault false);
      })
      (mkIf cfg.locales {
        i18n.supportedLocales = mkDefault (
          lib.unique [
            "C.UTF-8/UTF-8"
            "${config.i18n.defaultLocale}/UTF-8"
          ]
        );
      })
      (mkIf (cfg.journalMaxUse != null) {
        # `settings` replaced `extraConfig`; the stable release may have only the latter.
        services.journald =
          if options.services.journald ? settings then
            { settings.Journal.SystemMaxUse = mkDefault cfg.journalMaxUse; }
          else
            { extraConfig = "SystemMaxUse=${cfg.journalMaxUse}"; };
      })
    ]
  );
}
