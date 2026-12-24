# What the boot-* VM tests share: a target installed with the real disko script onto
# disks that live outside the VMs, an installer VM that does it, and a peer VM to
# reach the initrd from. Mechanics in tests/boot/harness.py.
#
# `layout` is what the target's disks look like: one of tests/boot/layouts. It gives the drives,
# the disko devices, and what the target and the installer need for that filesystem.
#
# Every secret here is a throwaway that exists for these VMs and opens nothing else.
#
# The target boots through Lanzaboote with the keys the disko hook made. A fresh set of firmware
# variables is Setup Mode, so nothing is enforcing until a test enrolls them, and the signed boot
# chain is the same with or without that. Each LUKS device is then bound to the target's TPM.
#
# The install gives each device a TPM slot on the installer's TPM, bound to no PCR, and a slot for
# the recovery key. The install tests keep both and install on the target's own TPM. The others are
# about a machine at the prompt and what a bind makes of it, on TPMs of their own, so their
# provisioning removes the install's slot once it has checked it is there (harness.py,
# `provision`). The `peer` VM is where initrd SSH comes from.
{
  pkgs,
  lib,
  # disko's module and nixosModules.bootSecurity.
  modules,
  layout ? import ./layouts/zfs-mirror.nix,
}:
let
  # The node's recovery key (the `luks/passphrase` secret): what is typed at a prompt.
  passphrase = "boot-harness-luks-passphrase";
  emergencyPassword = "boot-harness-emergency-password";
  # printf %s "$emergencyPassword" | openssl passwd -6 -salt fixturesalt -stdin
  emergencyHash = "$6$fixturesalt$dg7TavERzcB8gSqfMGH8lCpnLIYTtnZNxGqE20eACOd865zrKEQpQosTjx3j3TVhrUVhHFf93mcQ6b00hOBrB1";
  identitySecret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
  # printf %s "$identitySecret" | sha256sum
  identityHash = "a8ae6e6ee929abea3afcfc5258c8ccd6f85273e0d4626d26c7279f3250f77c8e";

  # Sparse, so nearly free.
  inherit (layout) diskMiB;
  # In the shell of QEMU's start script, so the Python side picks the disk set per boot.
  drives = map (letter: {
    name = letter;
    file = ''"$BOOT_DISKS"/${letter}.qcow2'';
    driveExtraOpts = {
      format = "qcow2";
      cache = "writeback";
      werror = "report";
      discard = "unmap";
    };
    deviceExtraOpts.serial = "disk-${letter}";
  }) layout.letters;

  hostId = "f0000b00";

  # Where an install puts the partitioning secrets of a machine called target.
  partitioningSecret = gen: file: "/run/partitioning-secrets/per-machine/target/${gen}/${file}";
  passwordFile = partitioningSecret "luks" "passphrase";
  identitySecretFile = partitioningSecret "volume-identity" "secret";
  hostKeyFile = partitioningSecret "initrd-ssh" "ssh_host_ed25519_key";
  # The initrd's hybrid post-quantum host key, as modules/boot-security.nix gives it.
  hybridHostKeyFile = partitioningSecret "initrd-ssh-pq" "ssh_host_mldsa44_ed25519_key";
  hybridHostKeyPath = "/var/lib/initrd-ssh/ssh_host_mldsa44_ed25519_key";

  # The WAN NIC, on the one VLAN of the test network. eth0 is QEMU's user network.
  wan = {
    interface = "eth1";
    address4 = "192.0.2.10";
    gateway4 = "192.0.2.1";
  };

  sshKeys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  sshPort = 2222;

in
{
  # What a test that builds its own machines around the target needs of the above.
  inherit
    drives
    hostId
    wan
    sshKeys
    passwordFile
    identitySecretFile
    hostKeyFile
    hybridHostKeyFile
    identityHash
    ;

  # testScript gets the helpers and these constants before its own text, and runs
  # main() through control.py's MutationProven handling.
  mkTest =
    {
      name,
      script,
      mutant ? "",
      extraModule ? { },
      targetModule ? { },
      # The mutant that leaves the keys unenrolled, so that nothing is enforcing.
      skipEnroll ? false,
      globalTimeout ? 3600,
      # What the target's seal tool is built from, for the mutant that takes a refusal out.
      sealEdit ? null,
      # More for the peer VM: the audit receiver (`audit.peer`), in the tests that use it.
      peerModule ? { },
      # More machines, and more constants for the script (a function of `nodes`), for the
      # test that installs through the real installer (tests/install-node.nix).
      extraNodes ? { },
      prelude ? (_: ""),
    }:
    pkgs.testers.runNixOSTest {
      inherit name globalTimeout;
      # The script drives VMs from threads and reaches into the driver's machine objects.
      skipLint = true;
      skipTypeCheck = true;

      imports = [ { nodes = extraNodes; } ];

      nodes.peer =
        { lib, ... }:
        {
          imports = [ peerModule ];
          virtualisation.memorySize = 768;
          virtualisation.vlans = [ 1 ];
          networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
            {
              address = wan.gateway4;
              prefixLength = 24;
            }
          ];
          environment.systemPackages = [ pkgs.openssh ];
        };

      nodes.installer =
        { nodes, ... }:
        {
          virtualisation.memorySize = 4096;
          virtualisation.cores = 2;
          virtualisation.qemu.drives = drives;
          # The install enrolls a TPM slot on each leg and refuses a machine without a
          # TPM. Which one this is, the harness decides at each start (NIX_SWTPM_DIR).
          virtualisation.tpm.enable = true;
          # In the VM's Nix database, so nixos-install can copy it to the new root.
          virtualisation.additionalPaths = [
            nodes.target.system.build.toplevel
            nodes.target.system.build.diskoScript
          ];
          networking.hostId = hostId;
          imports = [ layout.installer ];
          nix.settings.substituters = lib.mkForce [ ];
          environment.systemPackages = [
            # What a person at a rescue system, or an attacker with the disks, would use.
            pkgs.binutils
            pkgs.cryptsetup
            pkgs.dosfstools
            pkgs.gptfdisk
            pkgs.jq
            pkgs.nixos-install-tools
            pkgs.openssh
            pkgs.sbsigntool
            pkgs.util-linux
            pkgs.zstd
          ];
          nix.settings.experimental-features = [ "nix-command" ];
        };

      nodes.target =
        { config, lib, ... }:
        {
          imports = modules ++ [
            layout.target
            extraModule
            targetModule
          ];

          nixosCommon.bootSecurity = {
            enable = true;
            # The negative controls are specialisations.
            weakened = true;
            identity.hash = identityHash;
            emergency.passwordHash = emergencyHash;
            kernelParams = [ "iommu.strict=1" ];
            initrdSsh = {
              enable = true;
              port = sshPort;
              authorizedKeys = [ sshKeys.snakeOilEd25519PublicKey ];
              inherit hybridHostKeyPath;
              network = {
                inherit wan;
                kernelModules = [
                  "virtio_net"
                  "virtio_pci"
                ];
              };
            };
            install = {
              recoveryKeyFile = passwordFile;
              inherit identitySecretFile hostKeyFile hybridHostKeyFile;
            };
            sealPackage = lib.mkIf (sealEdit != null) (
              lib.mkForce (
                config.system.build.sealPackageFor (
                  let
                    edited = sealEdit config.system.build.sealText;
                  in
                  # Fails loudly when the listing moves, rather than proving nothing.
                  assert edited != config.system.build.sealText;
                  edited
                )
              )
            );
          };

          # Test nodes leave this off unless they have a specialisation, and nixos-install
          # runs it to install the bootloader.
          system.switch.enable = true;

          networking.hostId = hostId;

          # A real boot of a real disk: firmware, ESP, initrd, no 9p store, no kernel
          # handed to QEMU. virtualisation.fileSystems is forced empty so the qemu-vm
          # module's mkVMOverride stands aside and disko's fileSystems are the ones used.
          virtualisation = {
            memorySize = 4096;
            cores = 2;
            vlans = [ 1 ];
            tpm.enable = true;
            directBoot.enable = false;
            mountHostNixStore = false;
            useDefaultFilesystems = false;
            useEFIBoot = true;
            diskImage = null;
            fileSystems = lib.mkForce { };
            sharedDirectories = lib.mkForce { };
            qemu.drives = drives;
          };
          # qemu-vm forces this false, and initrd SSH's host key is an initrd secret.
          boot.loader.supportsInitrdSecrets = lib.mkOverride 9 true;
          # The test framework's panic-on-fail hides emergency mode.
          boot.initrd.systemd.services.panic-on-fail.enable = lib.mkForce false;

          # The test backdoor needs networkd in stage 2. useDHCP stays off because the
          # default would add a DHCP network to the initrd as well.
          networking.useNetworkd = true;
          networking.useDHCP = false;
          networking.firewall.enable = false;

          environment.systemPackages = [
            # The test's own reading of the TPM, the LUKS headers and the keyring.
            pkgs.cryptsetup
            pkgs.dosfstools
            pkgs.gptfdisk
            pkgs.jq
            pkgs.keyutils
            pkgs.lvm2
            pkgs.sbsigntool
            pkgs.tpm2-tools
            pkgs.util-linux
          ];
        };

      testScript =
        { nodes, ... }:
        ''
          MUTANT = "${mutant}"
          SKIP_ENROLL = ${if skipEnroll then "True" else "False"}
          QEMU_IMG = "${pkgs.qemu_kvm}/bin/qemu-img"
          TOPLEVEL = "${nodes.target.system.build.toplevel}"
          DISKO = "${nodes.target.system.build.diskoScript}"
          DISK_MIB = ${toString diskMiB}
          PASSPHRASE = "${passphrase}"
          EMERGENCY_PASSWORD = "${emergencyPassword}"
          EMERGENCY_HASH = "${emergencyHash}"
          PASSWORD_FILE = "${passwordFile}"
          IDENTITY_SECRET = "${identitySecret}"
          IDENTITY_SECRET_FILE = "${identitySecretFile}"
          IDENTITY_PATH = "${nodes.target.nixosCommon.bootSecurity.identity.path}"
          IDENTITY_HASH = "${identityHash}"
          HOST_KEY_FILE = "${hostKeyFile}"
          HOST_KEY_PATH = "${nodes.target.nixosCommon.bootSecurity.initrdSsh.hostKeyPath}"
          HYBRID_KEY_FILE = "${hybridHostKeyFile}"
          HYBRID_KEY_PATH = "${nodes.target.nixosCommon.bootSecurity.initrdSsh.hybridHostKeyPath}"
          KEX_ALGORITHMS = ${builtins.toJSON nodes.target.nixosCommon.bootSecurity.initrdSsh.kexAlgorithms}
          PKI_BUNDLE = "${nodes.target.nixosCommon.bootSecurity.pkiBundle}"
          SSH_KEY = "${sshKeys.snakeOilEd25519PrivateKey}"
          SSH_PORT = ${toString sshPort}
          WAN_INTERFACE = "${wan.interface}"
          WAN_ADDRESS = "${wan.address4}"
          LUKS_DEVICES = ${
            builtins.toJSON (lib.mapAttrs (_: v: v.device) nodes.target.boot.initrd.luks.devices)
          }
          TPM2_PLUGINS = "${nodes.target.systemd.package}/lib/cryptsetup"
          VIRT_FW_VARS = "${pkgs.python3Packages.virt-firmware}/bin/virt-fw-vars"
          OPENSSL = "${pkgs.openssl}/bin/openssl"
          KERNEL_PARAMS = ${builtins.toJSON nodes.target.nixosCommon.bootSecurity.kernelParams}
          DISK_LETTERS = ${builtins.toJSON layout.letters}
          ESP_LABELS = ${builtins.toJSON layout.espLabels}
          ${prelude nodes}
          ${builtins.readFile ./control.py}
          ${builtins.readFile ./harness.py}
          ${script}

          run_main(main)
        '';
    };
}
