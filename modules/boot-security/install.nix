# What an install does to each LUKS device, and what it puts on the new root.
#
# A device's key slots, from install to sealed. One mechanism, systemd-cryptenroll's TPM2 slot,
# in two states:
#
#   install   The device is formatted with a random key made in the installer's memory. Before
#             anything else is written, that key enrolls a TPM2 slot bound to this TPM and to NO
#             PCR, and adds the recovery key; then its own slot is removed and the key deleted.
#             Secure Boot is not enrolled yet, so there is no PCR 7 worth sealing to: until
#             `bind`, anything booted on this machine can ask its TPM for the disk key.
#   sealed    `boot-seal bind`, under enforcing Secure Boot, enrolls a slot sealed to PCR 7 and
#             removes the install's.
#
# A slot's state is read from its token, never assumed: `tpm2-pcrs` holds 7 or it does not.
{
  config,
  lib,
  pkgs,
}:
let
  cfg = config.nixosCommon.bootSecurity;
  inherit (cfg.names) installDir tool;
  installRoot = config.disko.rootMountPoint;
  cryptenroll = "${config.systemd.package}/bin/systemd-cryptenroll";
  cryptsetup = "${pkgs.cryptsetup}/bin/cryptsetup";
in
{
  # disko defines $device in the subshell these run in. Store paths, because the disko script's
  # closure is what reaches the installer. Nothing here prints a key: disko runs under `set -x`,
  # and a key is only ever a file's content.
  #
  # In this order, so that a failure at any point leaves a device nothing but the install key
  # opens, which the reboot forgets. An installer without a TPM, or without the recovery key, must
  # not produce a machine: the first could never unlock itself, the second never be recovered.
  leg = name: {
    passwordFile = "${installDir}/${name}.key";
    preCreateHook = ''
      key=${installDir}/${name}.key
      recovery=${lib.escapeShellArg cfg.install.recoveryKeyFile}
      [ -s "$recovery" ] || { echo "disko-hook: $recovery missing; refusing to install" >&2; exit 1; }
      tries=0
      while [ ! -e /dev/tpmrm0 ] && [ "$tries" -lt 15 ]; do ${pkgs.coreutils}/bin/sleep 1; tries=$((tries + 1)); done
      [ -e /dev/tpmrm0 ] || { echo "disko-hook: no TPM (/dev/tpmrm0) in this installer; refusing to install a machine that could not unlock itself" >&2; exit 1; }
      ${pkgs.coreutils}/bin/mkdir -p -m 0700 ${installDir}
      ( umask 077; ${pkgs.coreutils}/bin/head -c 32 /dev/urandom | ${pkgs.coreutils}/bin/base64 -w0 > "$key" )
    '';
    postCreateHook = ''
      key=${installDir}/${name}.key
      recovery=${lib.escapeShellArg cfg.install.recoveryKeyFile}
      # Bound to this TPM and to no PCR: `${tool} bind` replaces it.
      ${cryptenroll} --unlock-key-file="$key" --tpm2-device=auto --tpm2-pcrs= "$device" \
        || { echo "disko-hook: could not enroll a TPM slot on $device; refusing to install" >&2; exit 1; }
      # The recovery key, as it is typed: without a final newline.
      ${cryptsetup} luksAddKey --key-file "$key" "$device" <(${pkgs.coreutils}/bin/tr -d '\n' < "$recovery") \
        || { echo "disko-hook: could not add the recovery key to $device; refusing to install" >&2; exit 1; }
      ${cryptsetup} open --test-passphrase --key-file <(${pkgs.coreutils}/bin/tr -d '\n' < "$recovery") "$device" \
        || { echo "disko-hook: the recovery key does not open $device; refusing to install" >&2; exit 1; }
      # The mapping stays open; from here the install key opens nothing.
      ${cryptsetup} -q luksRemoveKey "$device" "$key" \
        || { echo "disko-hook: could not remove the install key from $device; refusing to install" >&2; exit 1; }
      ${pkgs.coreutils}/bin/rm -f "$key"
    '';
  };

  # Runs once the root is mounted, before nixos-install: a layout sets it as its root
  # filesystem's postMountHook. Idempotent, since `disko --mode mount` runs it again on a reinstall
  # that doesn't format. Without the initrd's host key the first bootloader install fails, and
  # without the identity secret the first boot refuses the root, so a missing one stops here.
  #
  # The signing keys are made here, on the machine, and never leave it. sbctl's own config points
  # it into the new root. --disable-landlock because its sandbox has no idea about /mnt.
  rootHook = ''
    place() { # src dst mode
      if [ ! -e "${installRoot}$2" ]; then
        [ -s "$1" ] || { echo "disko-hook: $1 missing; refusing to install" >&2; exit 1; }
        ${pkgs.coreutils}/bin/install -D -m "$3" "$1" "${installRoot}$2"
      fi
    }
    place ${lib.escapeShellArg cfg.install.identitySecretFile} ${lib.escapeShellArg cfg.identity.path} 0400
    ${lib.optionalString cfg.initrdSsh.enable ''
      place ${lib.escapeShellArg cfg.install.hostKeyFile} ${lib.escapeShellArg cfg.initrdSsh.hostKeyPath} 0400
      ${lib.optionalString (cfg.initrdSsh.hybridHostKeyPath != null) ''
        place ${lib.escapeShellArg cfg.install.hybridHostKeyFile} ${lib.escapeShellArg cfg.initrdSsh.hybridHostKeyPath} 0400
      ''}
    ''}
    if [ ! -e "${installRoot}${cfg.pkiBundle}/keys" ]; then
      printf 'keydir: %s/keys\nguid: %s/GUID\n' "${installRoot}${cfg.pkiBundle}" "${installRoot}${cfg.pkiBundle}" > /tmp/sbctl.conf
      ${pkgs.sbctl}/bin/sbctl --disable-landlock --config /tmp/sbctl.conf create-keys \
        || { echo "disko-hook: sbctl create-keys failed; refusing to install" >&2; exit 1; }
    fi
  '';
}
