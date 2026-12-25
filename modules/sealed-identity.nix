# agenix decrypting with an identity only this machine's TPM opens (lib/age.nix), in place of a
# key file anyone with the disk could copy.
#
# It says which machine, not which system: anything booted on this machine can open it. Keep it
# on an encrypted disk that only the machine's own signed boot opens (bootSecurity).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkDefault mkOption types;
  cfg = config.nixosCommon.sealedIdentity;
in
{
  options.nixosCommon.sealedIdentity = {
    enable = lib.mkEnableOption "decrypting agenix secrets with a post-quantum identity sealed by the TPM";
    path = mkOption {
      type = types.strMatching "/.*\\.cred";
      default = "/var/lib/age-identity/identity.cred";
      description = ''
        Where the sealed identity is. `age` opens it by its suffix. Its file system has to be
        mounted when activation runs in the initrd (`neededForBoot`, if it is not the root).
      '';
    };
    package = mkOption {
      type = types.package;
      default = import ../lib/age.nix {
        inherit pkgs;
        systemd = config.systemd.package;
      };
      defaultText = lib.literalMD "`lib/age.nix`, with this machine's systemd";
      description = "The `age` that opens the identity, and the command that makes it.";
    };
  };

  config = lib.mkIf cfg.enable {
    age = {
      # This identity and nothing else: agenix's default, the SSH host keys, would be plain
      # files that decrypt the same secrets.
      identityPaths = mkDefault [ cfg.path ];
      ageBin = mkDefault "${cfg.package}/bin/age";
    };
    environment.systemPackages = lib.optional (cfg.package ? tool) cfg.package.tool;
  };
}
