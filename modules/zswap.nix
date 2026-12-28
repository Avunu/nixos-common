# zswap: a compressed pool in RAM in front of a real swap device.
#
# Pages are compressed into the pool first and reach the disk only once it is full.
# With no device behind it the pool has nowhere to spill, which only moves the OOM
# kill earlier, so this refuses a machine without swap. (zram is the other design,
# for a machine that wants no disk swap at all; do not run both.)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkDefault mkOption types;
  cfg = config.nixosCommon.zswap;
  inherit (config.boot.kernelPackages) kernel;

  flag = b: if b then "1" else "0";

  # The crypto driver each compressor needs, as modules.builtin names it.
  drivers = {
    lz4 = "crypto/lz4.ko";
    lzo = "crypto/lzo.ko";
    zstd = "crypto/zstd.ko";
  };
in
{
  options.nixosCommon.zswap = {
    enable = lib.mkEnableOption "zswap in front of the machine's swap device";
    compressor = mkOption {
      type = types.enum (lib.attrNames drivers);
      default = "zstd";
      description = ''
        zstd keeps more in RAM, and suits machines with cores to spare. lz4
        decompresses several times faster, and suits machines where a page fault
        competes with the person or workload using the CPU.
      '';
    };
    maxPoolPercent = mkOption {
      type = types.ints.between 1 100;
      default = 20;
      description = "The most RAM the compressed pool may take, in percent.";
    };
    shrinker = mkOption {
      type = types.bool;
      default = true;
      description = "Write the coldest pages to disk before the pool is full.";
    };
    swappiness = mkOption {
      type = types.nullOr (types.ints.between 0 200);
      default = 100;
      description = ''
        `vm.swappiness`. Swapping into the pool costs about as little as dropping
        page cache, so 100 treats them alike. null leaves the kernel's.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.swapDevices != [ ];
        message = "nixosCommon.zswap: there is no swap device for the pool to spill to. Add one, or turn zswap off.";
      }
      {
        assertion = !config.zramSwap.enable;
        message = "nixosCommon.zswap: zramSwap is on too. Pages would be compressed twice; keep one.";
      }
    ];

    boot.kernelParams = [
      "zswap.enabled=1"
      "zswap.compressor=${cfg.compressor}"
      "zswap.max_pool_percent=${toString cfg.maxPoolPercent}"
      "zswap.shrinker_enabled=${flag cfg.shrinker}"
    ]
    # zsmalloc is the only allocator since 6.10; 6.18 dropped the parameter with the choice.
    ++ lib.optional (lib.versionOlder kernel.version "6.18") "zswap.zpool=zsmalloc";

    # The command line waits for a reboot. This sets the same on the running machine, so
    # a switch applies it. Not boot.kernel.sysfs: its path units start a changed setting's
    # service again before the new value is in place, and the old one stays.
    systemd.services.zswap-parameters = {
      description = "Apply the zswap settings to the running kernel";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        cd /sys/module/zswap/parameters
        echo ${cfg.compressor} >compressor
        echo ${toString cfg.maxPoolPercent} >max_pool_percent
        echo ${flag cfg.shrinker} >shrinker_enabled
        echo 1 >enabled
      '';
    };

    boot.kernel.sysctl = lib.mkIf (cfg.swappiness != null) {
      "vm.swappiness" = mkDefault cfg.swappiness;
    };

    # zswap reads its command line before any module can load. A compressor built as a
    # module is not there yet, and the kernel silently uses its default instead. So a
    # kernel without it built in fails the build.
    system.checks = [
      (pkgs.runCommand "check-zswap-compressor" { } ''
        builtin=$(find -L ${config.system.modulesTree}/lib/modules -name modules.builtin | head -n 1)
        [ -n "$builtin" ] || { echo "no modules.builtin in the kernel's modules" >&2; exit 1; }
        if ! grep -q '/${drivers.${cfg.compressor}}$' "$builtin"; then
          echo "nixosCommon.zswap.compressor = ${cfg.compressor}: kernel ${kernel.version} has it only as a module," >&2
          echo "so zswap would fall back to its default without saying so. Built in here:" >&2
          grep -oE '/(lz4|lzo|zstd)\.ko$' "$builtin" >&2 || true
          exit 1
        fi
        touch $out
      '')
    ];
  };
}
