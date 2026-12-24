# One disk with an ESP, random-key swap and a LUKS volume: a desktop, a laptop or a runner. `format`
# is btrfs or f2fs. The second drive is not the target's: it is what an attacker plugs in.
format:
let
  root = {
    btrfs = rootHook: {
      type = "btrfs";
      postMountHook = rootHook;
      subvolumes = {
        "@" = {
          mountpoint = "/";
          mountOptions = [ "compress=zstd" ];
        };
        "@nix" = {
          mountpoint = "/nix";
          mountOptions = [
            "compress=zstd"
            "noatime"
          ];
        };
      };
    };
    f2fs = rootHook: {
      type = "filesystem";
      format = "f2fs";
      mountpoint = "/";
      extraArgs = [
        "-O"
        "extra_attr,inode_checksum,sb_checksum,compression"
      ];
      postMountHook = rootHook;
    };
  };
in
{
  diskMiB = 40960;
  letters = [
    "a"
    "b"
  ];
  espLabels = [ "disk-main-ESP" ];

  installer.boot.supportedFilesystems = [ format ];

  target =
    { config, lib, ... }:
    let
      cfg = config.nixosCommon.bootSecurity;
    in
    {
      boot.supportedFilesystems = [ format ];
      disko.devices.disk.main = {
        type = "disk";
        device = "/dev/disk/by-id/virtio-disk-a";
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "1G";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            swap = {
              size = "2G";
              content = {
                type = "swap";
                randomEncryption = true;
              };
            };
            luks = {
              size = "100%";
              content = (import ../../../lib/disk.nix { inherit lib; }).luks {
                inherit (cfg.install) leg;
                name = "crypt-root";
                content = root.${format} cfg.install.rootHook;
              };
            };
          };
        };
      };
    };
}
