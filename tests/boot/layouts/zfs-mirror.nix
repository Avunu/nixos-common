# Two disks, each with an ESP, random-key swap and a LUKS leg of a mirrored ZFS pool: the layout
# nixos-cluster-orchestration's nodes have.
{
  diskMiB = 40960;
  letters = [
    "a"
    "b"
  ];
  espLabels = [
    "disk-nvme0-ESP"
    "disk-nvme1-ESP"
  ];

  installer = {
    boot.supportedFilesystems = [ "zfs" ];
    boot.zfs.forceImportRoot = false;
  };

  target =
    { config, lib, ... }:
    let
      disk = letter: esp: {
        type = "disk";
        device = "/dev/disk/by-id/virtio-disk-${letter}";
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "1G";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = esp;
                # A dead disk's ESP must not hold up the boot from the other.
                mountOptions = [
                  "umask=0077"
                  "nofail"
                  "x-systemd.device-timeout=30s"
                ];
              };
            };
            swap = {
              size = "2G";
              content = {
                type = "swap";
                priority = 100;
                randomEncryption = true;
                mountOptions = [
                  "defaults"
                  "nofail"
                  "x-systemd.device-timeout=30s"
                ];
              };
            };
            luks = {
              size = "100%";
              content = (import ../../../lib/disk.nix { inherit lib; }).luks {
                inherit (config.nixosCommon.bootSecurity.install) leg;
                name = "crypt-${letter}";
                redundant = true;
                content = {
                  type = "zfs";
                  pool = "rpool";
                };
              };
            };
          };
        };
      };
      dataset = mountpoint: {
        type = "zfs_fs";
        inherit mountpoint;
        options.mountpoint = "legacy";
      };
    in
    {
      boot.supportedFilesystems = [ "zfs" ];
      boot.zfs.forceImportRoot = false;
      nixosCommon.bootSecurity = {
        espMounts = [
          "/boot"
          "/boot-fallback"
        ];
        zfs.pool = "rpool";
      };
      disko.devices = {
        disk.nvme0 = disk "a" "/boot";
        disk.nvme1 = disk "b" "/boot-fallback";
        zpool.rpool = {
          type = "zpool";
          mode = "mirror";
          options = {
            ashift = "12";
            autotrim = "on";
          };
          rootFsOptions = {
            compression = "zstd";
            xattr = "sa";
            acltype = "posixacl";
            mountpoint = "none";
          };
          datasets = {
            root = dataset "/" // {
              postMountHook = config.nixosCommon.bootSecurity.install.rootHook;
            };
            nix = dataset "/nix";
          };
        };
      };
    };
}
