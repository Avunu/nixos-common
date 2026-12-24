# Boot security without booting it: a machine that forces one of the controls off is refused, by
# the reason that names it, and a closure that could not unlock or not fit the ESP does not build.
{
  inputs,
  nixpkgs,
  pkgs,
  self,
  ...
}:
let
  inherit (nixpkgs) lib;
  expect = import ../lib/expect.nix { inherit lib pkgs; };

  machineOn =
    layout: extra:
    lib.nixosSystem {
      modules = [
        inputs.disko.nixosModules.disko
        self.nixosModules.bootSecurity
        layout.target
        {
          nixpkgs.hostPlatform = "x86_64-linux";
          networking.hostId = "f0000b00";
          system.stateVersion = lib.trivial.release;
          nixosCommon.bootSecurity = {
            enable = true;
            identity.hash = lib.mkDefault (lib.fixedWidthString 64 "0" "1");
            emergency.passwordHash = "$6$fixturesalt$x";
            install = {
              recoveryKeyFile = "/run/keys/recovery";
              identitySecretFile = "/run/keys/identity";
            };
          };
        }
        extra
      ];
    };
  machine = machineOn (import ./layouts/single.nix "btrfs");
  mirror = machineOn (import ./layouts/zfs-mirror.nix);
  f2fs = machineOn (import ./layouts/single.nix "f2fs");

  problems = m: map (a: a.message) (lib.filter (a: !a.assertion) m.config.assertions);
  refused = text: extra: lib.any (lib.hasInfix text) (problems (machine extra));
  ours = lib.filter (lib.hasInfix "nixosCommon.bootSecurity");
  force = lib.mkForce;
  initrdUnit = name: value: { boot.initrd.systemd.services.${name} = value; };

  plain = (machine { }).config;
  text = plain.system.build.sealText;

  facts = {
    "btrfs, f2fs and a ZFS mirror are accepted" = lib.all (m: ours (problems (m { })) == [ ]) [
      machine
      f2fs
      mirror
    ];
    "off, it changes nothing in the boot" =
      let
        off = machine { nixosCommon.bootSecurity.enable = force false; };
      in
      !(off.config.boot.initrd.systemd.services ? volume-identity-check)
      && !off.config.boot.lanzaboote.enable;
    "no secrets yet is refused, and says so" =
      let
        bare = lib.nixosSystem {
          modules = [
            inputs.disko.nixosModules.disko
            self.nixosModules.bootSecurity
            {
              nixpkgs.hostPlatform = "x86_64-linux";
              nixosCommon.bootSecurity.enable = true;
            }
          ];
        };
      in
      lib.any (lib.hasInfix "generate this host's boot secrets first") (problems bare);

    "Lanzaboote off" = refused "boot.lanzaboote.enable must stay on" {
      boot.lanzaboote.enable = force false;
    };
    "upstream's install hook" = refused "must be the guarded hook" {
      boot.loader.external.installHook = lib.mkOverride 10 "/bin/true";
    };
    "a LUKS device under another name" = refused "each named crypt-*" {
      boot.initrd.luks.devices.other.device = "/dev/sdz";
    };
    "a LUKS device that does not wait for the TPM" = refused "needs tpm2-device=auto" {
      boot.initrd.luks.devices.crypt-x.device = "/dev/sdz";
    };
    "an initrd without TPM support" = refused "tpm2.enable must stay on" {
      boot.initrd.systemd.tpm2.enable = force false;
    };
    "plaintext swap" = refused "every swap device needs randomEncryption" {
      swapDevices = [ { device = "/dev/sdz"; } ];
    };
    "an emergency shell for anyone" = refused "emergencyAccess has to be a crypt(3) hash" {
      boot.initrd.systemd.emergencyAccess = force true;
    };
    "an emergency shell with no password" = refused "emergencyAccess has to be a crypt(3) hash" {
      boot.initrd.systemd.emergencyAccess = force "";
    };
    "the boot menu's editor" = refused "the boot menu's editor grants root" {
      boot.loader.systemd-boot.editor = force true;
    };
    "NVRAM writes" = refused "no NVRAM writes" { boot.loader.efi.canTouchEfiVariables = force true; };
    "a forced kernel command line" = refused "boot.kernelParams must keep" {
      boot.kernelParams = force [ "quiet" ];
    };
    "a debug shell" = refused "holds a debug shell" { boot.kernelParams = [ "boot.shell_on_fail" ]; };
    "a specialisation" = refused "specialisation is set" { specialisation.x.configuration = { }; };
    "no identity check" = refused "volume-identity-check must run" (
      initrdUnit "volume-identity-check" { enable = force false; }
    );
    "a late identity check" = refused "volume-identity-check must run" (
      initrdUnit "volume-identity-check" { before = force [ "initrd-switch-root.target" ]; }
    );
    "no encryption check" = refused "root-encryption-check must run" (
      initrdUnit "root-encryption-check" { enable = force false; }
    );
    "no PCR burn" = refused "emergency-pcr-burn must run" (
      initrdUnit "emergency-pcr-burn" { enable = force false; }
    );
    "a shell even when the burn fails" = refused "emergency-pcr-burn must run" (
      initrdUnit "emergency-pcr-burn" { requiredBy = force [ ]; }
    );
    "a root by label" = refused "/ (/dev/disk/by-label/nixos)" {
      fileSystems."/".device = force "/dev/disk/by-label/nixos";
    };
    "a plaintext disk the initrd mounts" = refused "/var/lib (/dev/sdz)" {
      fileSystems."/var/lib" = {
        device = "/dev/sdz";
        fsType = "ext4";
        neededForBoot = true;
      };
    };
    "initrd SSH without a NIC driver" = refused "initrdSsh.network.kernelModules must be set" {
      nixosCommon.bootSecurity = {
        initrdSsh = {
          enable = true;
          authorizedKeys = [ "ssh-ed25519 AAAA" ];
          network.wan = {
            interface = "eth0";
            address4 = "192.0.2.1";
            gateway4 = "192.0.2.2";
          };
        };
        install.hostKeyFile = "/run/keys/host";
      };
    };
    "a wider ZFS scan" = lib.any (lib.hasInfix "zfs must scan only /dev/mapper") (
      problems (mirror {
        boot.zfs.devNodes = force "/dev/disk/by-id";
      })
    );

    "a plaintext disk the boot does not need is the host's business" =
      ours (
        problems (machine {
          fileSystems."/srv/scratch" = {
            device = "/dev/sdz";
            fsType = "ext4";
          };
        })
      ) == [ ];
    "the seal tool enrolls no Microsoft keys unless asked" =
      !lib.hasInfix "enroll-keys --microsoft" text
      &&
        lib.hasInfix "enroll-keys --microsoft"
          (machine {
            nixosCommon.bootSecurity.enrollMicrosoftKeys = true;
          }).config.system.build.sealText;
    "the metrics take the prefix" =
      lib.hasInfix "node_boot_tpm_tokens" plain.system.build.auditText
      && lib.hasInfix "node_root_plain_devices" plain.system.build.auditText
      && !lib.hasInfix "@prefix@" plain.system.build.auditText;
  };

  build = m: m.config.system.build;
  noTpm = machine { boot.initrd.systemd.tpm2.enable = force false; };
in
pkgs.runCommand "boot-eval" { } ''
  cat ${expect "boot-refusals-${lib.trivial.release}" facts}
  # The build gates: pass as they are, and fail for the reason each exists for.
  cat ${(build (machine { })).initrdContents} ${(build (machine { })).espBudgetFor 1024} > /dev/null
  cat ${plain.nixosCommon.bootSecurity.sealPackage}/bin/boot-seal > /dev/null
  grep -q "MISSING /lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so" ${pkgs.testers.testBuildFailure (build noTpm).initrdContents}/testBuildFailure.log
  grep -q " MiB of 1 MiB" ${
    pkgs.testers.testBuildFailure ((build (machine { })).espBudgetFor 1)
  }/testBuildFailure.log
  touch $out
''
