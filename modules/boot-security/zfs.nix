# The parts of boot security only a ZFS root needs: what the import may look at, and when.
{
  config,
  lib,
  ...
}:
let
  cfg = config.nixosCommon.bootSecurity;
  inherit (cfg.zfs) pool;
  gateName = "${pool}-unlock-gate";

  legs = lib.mapAttrsToList (name: v: {
    inherit name;
    inherit (v) device;
  }) config.boot.initrd.luks.devices;

  # `systemd-cryptsetup@crypt\x2da.service`: the leg's own unit, escaped as systemd generates it
  # from the crypttab name.
  cryptsetupUnit = name: "systemd-cryptsetup@${lib.replaceStrings [ "-" ] [ "\\x2d" ] name}.service";
in
{
  options.nixosCommon.bootSecurity.zfs.pool = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "rpool";
    description = "The pool the root is on, when it is on ZFS. Its LUKS devices may be a mirror.";
  };

  config = lib.mkIf (cfg.enable && pool != null) {
    assertions = [
      {
        assertion = config.boot.zfs.devNodes == "/dev/mapper";
        message = "nixosCommon.bootSecurity: zfs must scan only /dev/mapper, or a plaintext pool on the raw partitions can be imported.";
      }
    ];

    # Only opened dm-crypt mappings are candidates. A plaintext forged pool on the raw partitions
    # is not even scanned. Degraded import works through this in both directions, which is why it
    # isn't by-id.
    boot.zfs.devNodes = "/dev/mapper";

    # -P, not -L: with -L the paths become /dev/dm-N and it false-alarms. A leg that is gone shows
    # up by its GUID, so it isn't counted: a DEGRADED pool isn't a plaintext one.
    nixosCommon.bootSecurity.audit.storage = ''
      local bad=0 vdevs v
      if vdevs=$(zpool list -vHP ${pool}); then
        for v in $(printf '%s\n' "$vdevs" | awk '$1 ~ /^\// {print $1}'); do
          case "$v" in
            /dev/mapper/crypt-*)
              # A name proves nothing: the mapping must really be dm-crypt.
              dmsetup table "$(basename "$v")" | grep -q ' crypt ' || bad=$((bad + 1))
              ;;
            *) bad=$((bad + 1)) ;;
          esac
        done
      else
        bad=$((bad + 1))
      fi
      echo "${cfg.names.metricPrefix}_zpool_plain_vdevs $bad"
    '';

    boot.initrd.systemd = {
      # nixpkgs' import loops 60s, tries once more, then exits 1, and is not ordered
      # after cryptsetup. So without this a human has about a minute from power-on,
      # and a mistyped passphrase can lose the race and import the pool DEGRADED.
      #
      # A leg holds the import only while its unit could still produce the mapping:
      #   - `failed`: it never will (bad header, not LUKS, I/O error), so give it up.
      #     tries=0 means a wrong passphrase never gets here.
      #   - `activating`: it is asking for a passphrase, or trying one. Wait, for as
      #     long as that takes.
      #   - anything else, past the deadline: the unit never started. Its device did
      #     not appear within x-systemd.device-timeout, so its job failed by
      #     dependency, which leaves it `inactive` rather than `failed`.
      # One bad leg must never take the mirror down with it: on the node it would be
      # an outage nobody can type their way out of.
      services.${gateName} = {
        description = "Wait for every LUKS leg of ${pool} that can still open";
        unitConfig.DefaultDependencies = false;
        before = [ "zfs-import-${pool}.service" ];
        requiredBy = [ "zfs-import-${pool}.service" ];
        conflicts = [ "shutdown.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = "infinity";
        };
        script = ''
          deadline=$(($(date +%s) + 30))
          while :; do
            pending=0
            ${lib.concatMapStrings (l: ''
              if [ ! -e /dev/mapper/${l.name} ]; then
                case "$(systemctl show -p ActiveState --value "${cryptsetupUnit l.name}")" in
                  failed) ;;
                  activating|active|reloading) pending=1 ;;
                  *) [ "$(date +%s)" -ge "$deadline" ] || pending=1 ;;
                esac
              fi
            '') legs}
            [ "$pending" = 0 ] && break
            sleep 1
          done
        '';
      };

      # A leg given up on stays `failed` through switch-root, in stage 2, as a unit
      # stage 2 has never heard of. That is the one state a pull deploy reads as a bad
      # closure, on a node whose only problem is a disk (lib/cluster-upgrade.nix). The
      # DEGRADED pool is what says so, and it says it for every way of losing a leg.
      services.forget-given-up-legs = {
        description = "Do not carry failed cryptsetup units into stage 2";
        unitConfig.DefaultDependencies = false;
        after = [ "initrd-fs.target" ];
        before = [
          "initrd.target"
          "initrd-cleanup.service"
        ];
        wantedBy = [ "initrd.target" ];
        serviceConfig.Type = "oneshot";
        script = "systemctl reset-failed 'systemd-cryptsetup@*.service'";
      };
    };
  };
}
