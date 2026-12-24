# The parts of boot security only a root that is not on ZFS needs (btrfs, f2fs, ext4).
#
# The root is mounted by its mapping, /dev/mapper/crypt-*, never by a label or a UUID anyone can
# copy to a plaintext partition. That is not enough for btrfs: the kernel assembles a filesystem
# from every device that carries its ID, so what the mount really uses is read back and checked.
{
  config,
  lib,
  utils,
  ...
}:
let
  cfg = config.nixosCommon.bootSecurity;

  # What the initrd mounts from a disk: the root, /nix, and whatever else a boot needs early. A bind
  # or an overlay is made of these.
  needed = lib.filter (
    fs:
    utils.fsNeededForBoot fs
    && !lib.elem fs.fsType [
      "tmpfs"
      "overlay"
    ]
    && !lib.any (o: lib.elem o fs.options) [
      "bind"
      "rbind"
    ]
  ) (lib.attrValues config.fileSystems);
  mountPoints = map (fs: fs.mountPoint) needed;
  inInitrd = m: if m == "/" then "/sysroot" else "/sysroot${m}";
  unencrypted = lib.filter (fs: !lib.hasPrefix "/dev/mapper/crypt-" (toString fs.device)) needed;

  # plain_devices MOUNTPOINT: prints each block device under the filesystem there that is not
  # dm-crypt, or "nothing" when it can't tell. A name proves nothing; the kernel's dm UUID says
  # what made the mapping. Bash alone: it also runs in the initrd.
  plainDevices = ''
    plain_devices() {
      local mnt dev line fstype source fs d uuid devices=()
      while read -r line; do
        read -r _ _ dev _ mnt _ <<< "$line"
        [ "$mnt" = "$1" ] || continue
        read -r fstype source _ <<< "''${line#* - }"
        devices=("/sys/dev/block/$dev")
        if [ "$fstype" = btrfs ]; then
          # btrfs mounts under a device number of its own. The mount names one member; the
          # filesystem that has it lists them all.
          devices=()
          for fs in /sys/fs/btrfs/*/devices; do
            for d in "$fs"/*; do
              if [ "$source" -ef "/dev/''${d##*/}" ]; then devices=("$fs"/*); fi
            done
          done
        fi
      done < /proc/self/mountinfo
      if [ "''${#devices[@]}" = 0 ]; then echo nothing; return; fi
      for d in "''${devices[@]}"; do
        uuid=""
        if [ -r "$d/dm/uuid" ]; then read -r uuid < "$d/dm/uuid" || true; fi
        case "$uuid" in
          CRYPT-LUKS2-*) ;;
          *) echo "''${d##*/}" ;;
        esac
      done
    }
  '';
in
{
  config = lib.mkIf (cfg.enable && cfg.zfs.pool == null) {
    assertions = [
      {
        assertion = unencrypted == [ ];
        message = "nixosCommon.bootSecurity: a filesystem the initrd mounts is not on an opened LUKS device (/dev/mapper/crypt-*): ${
          lib.concatMapStringsSep ", " (fs: "${fs.mountPoint} (${toString fs.device})") unencrypted
        }";
      }
    ];

    nixosCommon.bootSecurity.audit.storage = ''
      ${plainDevices}
      echo "${cfg.names.metricPrefix}_root_plain_devices $(for m in ${lib.escapeShellArgs mountPoints}; do plain_devices "$m"; done | wc -l)"
    '';

    # Beside volume-identity-check, and with its ordering: before anything is read from the root.
    boot.initrd.systemd.services.root-encryption-check = {
      description = "Refuse a root filesystem with a device that is not encrypted";
      unitConfig = {
        DefaultDependencies = false;
        RequiresMountsFor = map inInitrd mountPoints;
      };
      before = [
        "initrd-root-fs.target"
        "initrd-parse-etc.service"
        "initrd-find-nixos-closure.service"
        "initrd-nixos-activation.service"
        "initrd-switch-root.target"
      ];
      requiredBy = [ "initrd-root-fs.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        TimeoutStartSec = "30s";
        StandardOutput = "journal+console";
        StandardError = "journal+console";
      };
      script = ''
        ${plainDevices}
        plain="$(for m in ${lib.escapeShellArgs (map inInitrd mountPoints)}; do plain_devices "$m"; done)"
        if [ -n "$plain" ]; then
          echo "root-encryption: NOT ENCRYPTED ($plain). Refusing to boot this root." > /dev/console
          echo "root-encryption: NOT ENCRYPTED ($plain). Refusing to boot this root."
          sleep 1
          systemctl halt --force --force
          exit 1
        fi
        echo "root-encryption: OK"
      '';
    };
  };
}
