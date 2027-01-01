# What nixosCommon.firmware.exclude leaves of linux-firmware, on a small stand-in for it.
{
  inputs,
  pkgs,
  self,
  ...
}:
let
  inherit (inputs.nixpkgs) lib;
  machine = lib.nixosSystem {
    modules = [
      self.nixosModules.firmware
      {
        nixpkgs = {
          hostPlatform = "x86_64-linux";
          overlays = lib.mkBefore [
            (_: prev: {
              linux-firmware =
                prev.runCommand "linux-firmware-1"
                  {
                    version = "1";
                    meta.license = lib.licenses.free;
                  }
                  ''
                    mkdir -p $out/lib/firmware/{keep,mellanox,mrvl/prestera}
                    cd $out/lib/firmware
                    echo loose > iwlwifi.ucode
                    echo keep > keep/a.bin
                    echo no > mellanox/b.bin
                    echo no > mrvl/prestera/c.bin
                    echo wifi > mrvl/sd8897.bin
                    ln -s ../keep/a.bin mrvl/link.bin
                  '';
            })
          ];
        };
        hardware.enableRedistributableFirmware = true;
        nixosCommon.firmware.exclude = [
          "mellanox"
          "mrvl/prestera"
          "not-in-this-release"
        ];
        system.stateVersion = lib.trivial.release;
      }
    ];
  };
  trimmed = machine.pkgs.linux-firmware;
  inherit (machine.config.hardware) firmware;
in
pkgs.runCommand "firmware"
  {
    nativeBuildInputs = [ pkgs.zstd ];
    exportReferencesGraph = [
      "closure"
      trimmed
    ];
  }
  ''
    cd ${trimmed}/lib/firmware
    find . -type f -o -type l | sort > $TMPDIR/left
    diff $TMPDIR/left - <<'EOF'
    ./iwlwifi.ucode.zst
    ./keep/a.bin.zst
    ./mrvl/link.bin.zst
    ./mrvl/sd8897.bin.zst
    EOF
    [ "$(zstd -dc < mrvl/link.bin.zst)" = keep ]
    # Nothing refers to the whole package, or trimming would save nothing.
    ! grep -q 'linux-firmware-1' $NIX_BUILD_TOP/closure
    # NixOS takes it as it is, and does not compress it again.
    [ "$(readlink -f ${firmware}/lib/firmware/keep/a.bin.zst)" = ${trimmed}/lib/firmware/keep/a.bin.zst ]
    touch $out
  ''
