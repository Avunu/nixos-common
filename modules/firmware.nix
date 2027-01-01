# linux-firmware without the directories a machine has no hardware for. It is among the largest
# things on a small system, and most of it is for datacentres and phones.
{
  config,
  lib,
  ...
}:
let
  cfg = config.nixosCommon.firmware;
in
{
  options.nixosCommon.firmware.exclude = lib.mkOption {
    type = lib.types.listOf (
      lib.types.strMatching "[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*)*"
    );
    default = [ ];
    example = [
      "mellanox"
      "mrvl/prestera"
    ];
    description = ''
      Paths under `lib/firmware` to leave out of linux-firmware. Hardware that needs one does not
      work, and says so only in the kernel log. One that linux-firmware does not have is ignored,
      since upstream moves them.
    '';
  };

  config = lib.mkIf (cfg.exclude != [ ]) {
    nixpkgs.overlays = [
      (_final: prev: {
        linux-firmware =
          let
            # NixOS compresses firmware one link per file, each naming this whole package, which
            # would keep what is left out. So compress first, and copy what stays.
            compressed = prev.compressFirmwareZstd prev.linux-firmware;
          in
          prev.runCommand "linux-firmware-trimmed"
            {
              passthru = {
                # Already is: NixOS must not do it again.
                compressFirmware = false;
                inherit (prev.linux-firmware) version;
              };
              inherit (prev.linux-firmware) meta;
            }
            ''
              # A whole directory is skipped, not copied and deleted: these are the large ones.
              mkdir -p $out/lib/firmware
              for entry in ${compressed}/lib/firmware/*; do
                case " ${toString cfg.exclude} " in
                  *" ''${entry##*/} "*) ;;
                  *) cp -r "$entry" $out/lib/firmware/ ;;
                esac
              done
              chmod -R u+w $out/lib/firmware
              cd $out/lib/firmware
              rm -rf -- ${lib.escapeShellArgs cfg.exclude}
            '';
      })
    ];
  };
}
