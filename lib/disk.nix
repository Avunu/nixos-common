# lib.disk: the encrypted parts of a disko layout.
{ lib }:
{
  # A partition's `content`, inside LUKS and opened the way nixosCommon.bootSecurity needs it.
  #
  #   content = nixos-common.lib.disk.luks {
  #     inherit (config.nixosCommon.bootSecurity.install) leg;
  #     name = "crypt-root";
  #     content = { type = "filesystem"; format = "f2fs"; mountpoint = "/"; … };
  #   };
  #
  # The root filesystem's own content also needs
  # `postMountHook = config.nixosCommon.bootSecurity.install.rootHook`.
  luks =
    {
      name,
      content,
      leg,
      # One of several devices of a mirror: a dead one must not stop the boot.
      redundant ? false,
      # TRIM reveals which blocks are free.
      allowDiscards ? true,
    }:
    assert lib.assertMsg (lib.hasPrefix "crypt-" name) "lib.disk.luks: ${name} must start with crypt-";
    leg name
    // {
      type = "luks";
      inherit name content;
      extraFormatArgs = [
        "--type"
        "luks2"
      ];
      settings = {
        inherit allowDiscards;
        crypttabExtraOpts = [
          # A person mistyping at the prompt must not fail the unit.
          "tries=0"
        ]
        ++ lib.optional redundant "nofail"
        ++ [
          "x-systemd.device-timeout=30s"
          # Wait for the TPM and try its slot before asking anyone.
          "tpm2-device=auto"
        ];
      };
    };
}
