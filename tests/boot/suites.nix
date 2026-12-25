# The boot tests: each a script (…/NAME.py) with what the target needs for it. A mutant is the same
# test with one control taken out (tests/boot/mutants.nix).
{
  pkgs,
  lib,
  modules,
}:
let
  harness = import ./harness.nix { inherit pkgs lib modules; };
  skDummy = import ../lib/sk-dummy.nix { inherit pkgs; };
  single =
    format: args:
    (import ./harness.nix {
      inherit pkgs lib modules;
      layout = import ./layouts/single.nix format;
    }).mkTest
      (
        {
          name = "boot-${format}";
          script = ''
            FORMAT = "${format}"
            MKFS = "${
              {
                btrfs = "mkfs.btrfs -q -f";
                f2fs = "mkfs.f2fs -q -f";
              }
              .${format}
            }"
            SUBVOLUME = "${lib.optionalString (format == "btrfs") "@"}"
          ''
          + builtins.readFile ./single.py;
          targetModule =
            { lib, pkgs, ... }:
            {
              environment.systemPackages = [ pkgs.btrfs-progs ];
              # A signed entry that mounts a root in the clear. The module refuses to build one,
              # so its refusal goes too: what is left to stop the boot is the initrd's check.
              specialisation.plainroot.configuration = {
                assertions = lib.mkForce [ ];
                fileSystems = lib.mkForce {
                  "/" = {
                    device = "/dev/disk/by-id/virtio-disk-b";
                    fsType = format;
                    options = [ (if format == "btrfs" then "subvol=@" else "defaults") ];
                  };
                };
              };
            };
        }
        // args
      );
  test =
    defaults: args:
    harness.mkTest (
      defaults
      // {
        mutant = "";
      }
      // args
    );
in
{
  # What someone with the disks and the firmware console can do, against a machine with its own
  # keys enrolled and both LUKS devices bound to its TPM: change the unsigned parts of the ESP, read
  # everything on it, change what the firmware trusts or clear the TPM, replace the disks with
  # their own (keeping a byte copy of the ESP and of each LUKS header), and reach the genuine
  # initrd's emergency shell. Each case is a copy-on-write overlay of one enrolled machine, with
  # copies of its firmware variables and TPM.
  attack = test {
    name = "boot-attack";
    script = builtins.readFile ./attack.py;
    # Many more boots than the others.
    globalTimeout = 7200;
    # Signed entries an attacker reaches by editing the unsigned loader.conf. The built-in
    # negative controls are among them: each takes out one protection, and its case has to
    # show the attack working without it, or the case with it proves nothing.
    targetModule =
      { lib, ... }:
      let
        initrdService = name: value: { boot.initrd.systemd.services.${name} = value; };
      in
      {
        specialisation = {
          # A read that stalls is not a verdict: 1.3 item 8. The timeout is the unit's 30s.
          stallcheck.configuration = initrdService "volume-identity-check" {
            serviceConfig.ExecStartPre = lib.mkForce "/bin/sleep 120";
          };
          nocheck.configuration = initrdService "volume-identity-check" { enable = lib.mkForce false; };
          noburn.configuration = initrdService "emergency-pcr-burn" { enable = lib.mkForce false; };
          nopurge.configuration = initrdService "initrd-keyring-purge" { enable = lib.mkForce false; };
          # Without the gate the import gives up at about a minute: the quick way to emergency
          # mode on a genuine node.
          nogate.configuration = initrdService "rpool-unlock-gate" { enable = lib.mkForce false; };
          # The same, with a TPM the burn can't reach.
          burnfail.configuration = lib.mkMerge [
            (initrdService "rpool-unlock-gate" { enable = lib.mkForce false; })
            (initrdService "emergency-pcr-burn" {
              environment.TPM2TOOLS_TCTI = lib.mkForce "device:/dev/null";
            })
          ];
          # A failure before tpm2.target that sends the initrd straight to emergency mode, the
          # way systemd's own initrd targets do it (OnFailureJobMode=replace-irreversibly).
          # With `isolate` instead, the isolation stops udev's coldplug, the TPM device never
          # appears, and the boot waits with no burn and no shell: closed, but not this case.
          earlyfail.configuration = initrdService "earlyfail" {
            description = "Fail before the TPM is up";
            unitConfig = {
              DefaultDependencies = false;
              OnFailure = "emergency.target";
              OnFailureJobMode = "replace-irreversibly";
            };
            before = [
              "tpm2.target"
              "sysinit.target"
            ];
            wantedBy = [ "sysinit.target" ];
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "/bin/sh -c 'exit 1'";
            };
          };
        };
      };
  };

  # One disk of a mirror gone, in each way a disk can be gone. Nothing is bound to the TPM here, so
  # the surviving disk's passphrase is typed once: "unattended" below means that nothing else is
  # asked for. The ESP half: each one boots alone, and the guarded install hook refuses or skips
  # what it has to. Then two rescues: a damaged volume identity, and lost signing keys.
  degraded = test {
    name = "boot-degraded";
    script = builtins.readFile ./degraded.py;
    # On the disk already, so a test can install a second generation without copying one in.
    targetModule.specialisation.newgen.configuration.environment.etc."test-newgen".text = "2";
  };

  # The passphrase prompt, the path every other unlock falls back to. On a machine bound to the TPM
  # whose firmware has changed: the TPM refuses, and the prompt has to be there within seconds, on
  # the serial console, on the first VT and over initrd SSH. And on fresh firmware, where the TPM
  # has nothing to give, surviving a person: slow, wrong, on a different console, or behind a
  # failed boot.
  fallback = test {
    name = "boot-fallback";
    # An operator's FIDO2 key: OpenSSH's software security key stands in for the YubiKey.
    script = ''
      STAGE2_ADDRESS = "192.0.2.20"
      SK_SSH = "${skDummy}/bin/ssh"
      SK_PROVIDER = "${skDummy}/lib/sk-dummy.so"
      SK_KEY = "${../fixtures/sk-key/operator}"
      SK_OTHER_KEY = "${../fixtures/sk-key/other}"
    ''
    + builtins.readFile ./fallback.py;
    targetModule =
      { lib, pkgs, ... }:
      {
        # Beside the harness's plain ed25519 key: the initrd's sshd is given both.
        nixosCommon.bootSecurity.initrdSsh.authorizedKeys = [
          (lib.removeSuffix "\n" (builtins.readFile ../fixtures/sk-key/operator.pub))
        ];
        # Reached by editing the unsigned loader.conf, as an attacker can. Without the gate,
        # zfs-import-rpool fails at about a minute, which is the fast way to emergency mode.
        specialisation.nogate.configuration.boot.initrd.systemd.services.rpool-unlock-gate.enable =
          lib.mkForce false;
        # Before the test framework's 40-eth1, which would leave the NIC without an address.
        systemd.network.networks."25-stage2-wan" = {
          matchConfig.Name = harness.wan.interface;
          address = [ "192.0.2.20/24" ];
          networkConfig.LinkLocalAddressing = "no";
        };
        services.openssh.enable = true;
        users.users.root.openssh.authorizedKeys.keys = [
          (import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs).snakeOilEd25519PublicKey
        ];
      };
  };

  # Fresh install to a sealed machine, in the order a real one goes through it: the real disko
  # script on the machine's own TPM, with the keys it makes there; a first boot in Setup Mode that
  # nobody types into, on the TPM slot the install left; keys enrolled from the running OS; a boot
  # that enforces them; each device sealed to PCR 7; and then boots nobody types into, one of them
  # with the network cable out. On the way, a binding that would seal to a PCR 7 someone else can
  # reproduce, or that nothing on the device and no recovery key authorised, is refused.
  install = test {
    name = "boot-install";
    script = builtins.readFile ./install.py;
    targetModule =
      { lib, pkgs, ... }:
      {
        specialisation.newgen.configuration.environment.etc."test-newgen".text = "2";
        # Another signed kernel and initrd, reached through the unsigned loader.conf.
        specialisation.kernelupdate.configuration.boot.kernelPackages = lib.mkForce pkgs.linuxPackages_6_12;
      };
  };

  # One disk, whose root is not on ZFS: a desktop, a laptop or a runner.
  btrfs = single "btrfs";
  f2fs = single "f2fs";
}
