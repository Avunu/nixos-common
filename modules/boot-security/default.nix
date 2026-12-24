# Boot security: a disk that opens unattended on this machine, for this machine's own signed
# boot chain, and for nothing else.
#
# LUKS2 devices come from the layout (lib.disk). This adds the initrd that opens them from a TPM2
# slot sealed to PCR 7 and asks for the recovery key when the TPM refuses, Secure Boot through
# Lanzaboote with keys made on the machine, and a check that refuses any root filesystem that
# doesn't hold the volume identity secret. Emergency mode burns PCR 7 first, so a shell there can't
# ask the TPM for the key. `boot-seal` is how an operator binds it (seal.sh), and it refuses every
# binding someone else could reproduce. install.nix has the key slots' life.
#
# Every protection sits below or beside the filesystem, so it is the same on ZFS, btrfs and f2fs.
# What differs is how only decrypted devices are used: a ZFS import scans /dev/mapper alone
# (zfs.nix); any other root is mounted by its mapping, and the initrd checks that what it mounted
# is dm-crypt, since btrfs may pick up another device that carries the same filesystem ID.
#
# Needs disko's and Lanzaboote's modules (nixosModules.bootSecurity brings the latter).
{
  config,
  lib,
  options,
  pkgs,
  utils,
  ...
}:
let
  inherit (lib) mkOption types;

  cfg = config.nixosCommon.bootSecurity;
  opt = options.nixosCommon.bootSecurity;
  inherit (cfg.names) tool runDir stateDir;
  burnMarker = "${runDir}/pcr7-burned";
  proofFile = "${stateDir}/seal-proof";
  onZfs = cfg.zfs.pool != null;

  # Values a host may leave undefined until they exist. Reading one that is undefined throws a
  # missing-option error, which would bury the refusal that says what to do, so anything an
  # assertion can reach asks first.
  haveEmergencyHash = opt.emergency.passwordHash.isDefined;
  haveIdentityHash = opt.identity.hash.isDefined;
  identityHash = if haveIdentityHash then cfg.identity.hash else "";

  # Makes systemd-cryptsetup wait for the TPM, rather than ask for the passphrase because the
  # TPM's driver had not loaded yet. lib.disk sets it on every device.
  tpmOption = "tpm2-device=auto";
  luksDevices = config.boot.initrd.luks.devices;

  # nixpkgs removed the scripted initrd and this option with it; releases up to 26.05 have both.
  # A removed option is still declared, but hidden, and must be neither set nor read.
  systemdInitrdOptional = options.boot.initrd.systemd.enable.visible or true;
  devicePaths = lib.mapAttrsToList (_: v: v.device) luksDevices;

  install = import ./install.nix { inherit config lib pkgs; };

  # Upstream's hook writes to whatever is at /boot, so with the ESP unmounted it fills the
  # root filesystem and reports success. So this replaces it, and goes through two passes.
  #
  # The first decides, before any ESP changes: an unmounted ESP is skipped with a warning
  # (that is what keeps a node with a dead disk deployable), none mounted is a refusal, and
  # too little room is a refusal, since ENOSPC part way leaves a stale .tmp holding all the
  # remaining space and never reaches the next ESP. Only then does the second pass install.
  # So a refusal never leaves one ESP ahead of the other.
  #
  # `need` is twice the current kernel and initrd, which is a floor and no promise: lzbt
  # installs before it collects garbage, so a full-size generation has to fit alongside
  # whatever is already there. check-esp-budget below is what sizes the partition.
  #
  # Compare with lzbt's own hook at every Lanzaboote bump.
  # tests/boot-degraded.py's esp-* subtests are what catch a drift.
  lz = config.boot.lanzaboote;
  guardedHook = pkgs.writeShellScript "lzbt-guarded" ''
    PATH=${config.systemd.package}/lib/systemd:${pkgs.util-linux}/bin:${pkgs.coreutils}/bin:${pkgs.findutils}/bin:$PATH
    top=$(readlink -f /nix/var/nix/profiles/system)
    need=$(( 2 * ( $(stat -Lc %s "$top/kernel") + $(stat -Lc %s "$top/initrd") ) ))
    mounted=()
    for esp in ${lib.escapeShellArgs cfg.espMounts}; do
      if ! mountpoint -q "$esp"; then
        echo "lzbt-guard: WARNING: $esp is not a mountpoint, skipping it" >&2
        continue
      fi
      # lzbt names them <file>..tmp, next to the file they would become.
      find "$esp/EFI" "$esp/loader" -maxdepth 2 -name '*.tmp' -delete 2>/dev/null || true
      # Lanzaboote's stub packs these into the running initrd with no hash check, so a
      # signed boot must never leave them on an ESP it owns. A tripwire for drift:
      # systemd.import_credentials=no in the signed command line is the real control.
      if [ -d "$esp/loader/credentials" ] || compgen -G "$esp/EFI/Linux/*.extra" >/dev/null 2>&1; then
        echo "lzbt-guard: $esp carries loader/credentials or an *.extra companion dir; refusing" >&2
        exit 1
      fi
      avail=$(df --output=avail -B1 "$esp" | tail -n 1 | tr -d ' ')
      if [ "$avail" -lt "$need" ]; then
        echo "lzbt-guard: $esp has $avail bytes free, need $need; refusing" >&2
        exit 1
      fi
      mounted+=("$esp")
    done
    if [ "''${#mounted[@]}" = 0 ]; then
      echo "lzbt-guard: no ESP is mounted, refusing" >&2
      exit 1
    fi
    for esp in "''${mounted[@]}"; do
      ${lz.installCommand} \
        --public-key=${toString lz.publicKeyFile} \
        --private-key=${toString lz.privateKeyFile} \
        ${lib.optionalString (lz.protectedSystem != null) "--protected-system=${lz.protectedSystem}"} \
        "$esp" /nix/var/nix/profiles/system-*-link || exit 1
    done
  '';

  # A closure too big for the ESP should fail to build rather than fail at the boot that
  # needed it. lzbt installs before it collects garbage, so the peak is limit + 2 distinct
  # generations. A function, so that a test can prove it fails.
  espBudgetFor =
    espMiB:
    pkgs.runCommand "check-esp-budget" { } ''
      k=$(stat -Lc %s ${config.boot.kernelPackages.kernel}/${config.system.boot.loader.kernelFile})
      i=$(stat -Lc %s ${config.system.build.initialRamdisk}/initrd)
      total=$(( (k + i + 262144) * (${toString cfg.configurationLimit} + 2) + 1048576 ))
      echo "peak $((total / 1048576)) MiB of ${toString espMiB} MiB"
      [ "$total" -lt $(( ${toString espMiB} * 1048576 )) ]
      touch $out
    '';

  # systemd.import_credentials=no closes Lanzaboote's unverified path for ESP companion files into
  # the initrd. noresume stops the hibernate-resume generator reading an EFI variable anyone with
  # the disk can write, before anything has checked the root. Both are in the signed command line,
  # where loader.conf, which is unsigned, cannot drop them.
  requiredParams = [
    "systemd.import_credentials=no"
    "noresume"
  ];

  # Every signed generation stays bootable with PCR 7 intact for as long as the signing keys are the
  # same, on the ESP or copied off it. So no generation may be built without these.
  runsBefore =
    name: units:
    let
      unit = config.boot.initrd.systemd.services.${name} or null;
    in
    unit != null
    && unit.enable
    && lib.all (u: lib.elem u unit.before && lib.elem u unit.requiredBy) units;
  unweakened = [
    {
      assertion = runsBefore "volume-identity-check" [ "initrd-root-fs.target" ];
      message = "boot.initrd.systemd.services.volume-identity-check must run, and before initrd-root-fs.target: without it the signed initrd boots a forged root.";
    }
    {
      assertion = onZfs || runsBefore "root-encryption-check" [ "initrd-root-fs.target" ];
      message = "boot.initrd.systemd.services.root-encryption-check must run, and before initrd-root-fs.target: without it the signed initrd boots a root that is not encrypted.";
    }
    {
      assertion = runsBefore "emergency-pcr-burn" [
        "emergency.service"
        "rescue.service"
      ];
      message = "boot.initrd.systemd.services.emergency-pcr-burn must run, and be required by emergency.service and rescue.service: without it an initrd shell can ask the TPM for the disk key.";
    }
    {
      assertion = lib.hasInfix "lzbt-guarded" (toString config.boot.loader.external.installHook);
      message = "boot.loader.external.installHook must be the guarded hook: upstream's writes to the root filesystem when the ESP is unmounted, and reports success.";
    }
    {
      # loader.conf on the ESP is unsigned, so anyone with the disk can select any signed entry, and
      # the protections a specialisation drops go with it.
      assertion = config.specialisation == { };
      message = "specialisation is set, and anyone with the disk can choose which one boots.";
    }
  ];

  # What both scripts are told about this machine.
  shellValues = ''
    devices=(${lib.escapeShellArgs devicePaths})
    identity_path=${lib.escapeShellArg cfg.identity.path}
    identity_hash=${lib.escapeShellArg identityHash}
    burn_marker=${burnMarker}
    proof_file=${proofFile}
  '';

  # Text, so that a test can take a control out of it.
  auditText = ''
    export PATH=${
      lib.makeBinPath (
        lib.optional onZfs config.boot.zfs.package
        ++ [
          pkgs.coreutils
          pkgs.cryptsetup
          pkgs.findutils
          pkgs.gawk
          pkgs.gnugrep
          pkgs.jq
          pkgs.lvm2
          pkgs.util-linux
        ]
      )
    }
    esps=(${lib.escapeShellArgs cfg.espMounts})
    ${shellValues}
    storage_audit() {
      ${cfg.audit.storage}
    }
    extra_audit() {
      :
      ${cfg.audit.extra}
    }
  ''
  + lib.replaceStrings [ "@prefix@" ] [ cfg.names.metricPrefix ] (builtins.readFile ./audit.sh);

  sealText = ''
    tool=${tool}
    audit_service=${cfg.names.audit}.service
    db_cert=${lib.escapeShellArg "${cfg.pkiBundle}/keys/db/db.pem"}
    token_plugins=${config.systemd.package}/lib/cryptsetup
    microsoft=${if cfg.enrollMicrosoftKeys then "1" else "0"}
    ${shellValues}
    # A machine whose owner didn't ask for Microsoft's keys has no command that enrolls them.
    enroll_with_microsoft() {
      ${
        if cfg.enrollMicrosoftKeys then
          "sbctl enroll-keys --microsoft"
        else
          ''echo "enrollMicrosoftKeys is off" >&2; exit 1''
      }
    }
    storage_status() {
      ${if onZfs then "zpool status ${cfg.zfs.pool} | grep -E 'state:|crypt-' || true" else ":"}
    }
  ''
  + builtins.readFile ./seal.sh;

  sealPackageFor =
    text:
    pkgs.writeShellApplication {
      name = tool;
      runtimeInputs = lib.optional onZfs config.boot.zfs.package ++ [
        config.systemd.package
        pkgs.coreutils
        pkgs.cryptsetup
        pkgs.gawk
        pkgs.gnugrep
        pkgs.jq
        pkgs.openssl
        pkgs.sbctl
        pkgs.tpm2-tools
        pkgs.util-linux
      ];
      inherit text;
    };

  # A closure whose initrd cannot unlock unattended must fail to build, not fail at the boot that
  # needed it. systemd-cryptsetup opens a device through libcryptsetup's token plugin, which loads
  # the TPM libraries at run time, so nothing but the initrd's own file list says they are there.
  initrdContents =
    pkgs.runCommand "check-initrd-contents"
      {
        nativeBuildInputs = [
          pkgs.zstd
          pkgs.cpio
          pkgs.gnugrep
          pkgs.gnused
        ];
      }
      ''
        f=${config.system.build.initialRamdisk}/initrd
        zstd -dc "$f" | cpio -t --quiet 2>/dev/null | sed 's|^\./||; s|^|/|' > list
        bad=0
        for want in \
          /lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so \
          /lib/libtss2-esys.so \
          /lib/libtss2-tcti-device.so; do
          grep -qF -- "$want" list || { echo "MISSING $want"; bad=$((bad + 1)); }
        done
        [ "$bad" = 0 ]
        echo "the initrd holds the TPM token plugin and the libraries it loads"
        touch $out
      '';

in
{
  imports = [
    ./initrd-ssh.nix
    ./plain-root.nix
    ./zfs.nix
  ];

  options.nixosCommon.bootSecurity = {
    enable = lib.mkEnableOption "encrypted disks that unlock from the TPM, under Secure Boot";

    espMounts = mkOption {
      type = types.nonEmptyListOf types.str;
      default = [ "/boot" ];
      description = "The ESPs. The first is efiSysMountPoint; the rest are extraEfiSysMountPoints.";
    };

    espMiB = mkOption {
      type = types.ints.positive;
      default = 1024;
      description = "The smallest ESP's size. A closure whose generations could not fit fails to build.";
    };

    configurationLimit = mkOption {
      type = types.ints.between 2 5;
      default = 5;
      description = ''
        Generations kept on the ESP. This bounds only what stays on the ESP: a signed generation
        anyone copied off it still passes PCR 7 when put back, for as long as the Secure Boot
        signing keys are the same. Retiring a generation for good needs new signing keys and a
        rebind.
      '';
    };

    pkiBundle = mkOption {
      type = types.str;
      default = "/var/lib/sbctl";
      description = "Secure Boot signing keys, on the encrypted root.";
    };

    enrollMicrosoftKeys = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether `boot-seal enroll` puts Microsoft's keys in db rather than only the option ROMs
        this boot measured, by hash. Bind refuses either way when PCR 7 records an authority other
        than this machine's own certificate, so with Microsoft's CA enrolled and an option ROM it
        signed, the machine can't be bound at all. Turning this on is a risk acceptance: it lets
        Microsoft-signed software run under Secure Boot on this machine.
      '';
    };

    identity = {
      hash = mkOption {
        type = types.strMatching "[0-9a-f]{64}";
        description = "sha256 of the volume identity secret. Compiled into the signed initrd.";
      };
      path = mkOption {
        type = types.str;
        default = "/var/lib/volume-identity/secret";
        description = "Where the secret lives on the root filesystem.";
      };
    };

    emergency.passwordHash = mkOption {
      type = types.str;
      description = "crypt(3) hash for boot.initrd.systemd.emergencyAccess.";
    };

    kernelParams = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [
        "intel_iommu=on"
        "iommu.strict=1"
      ];
      description = "Hardware-specific kernel parameters that belong to the boot's security, such as the IOMMU's.";
    };

    weakened = mkOption {
      type = types.bool;
      default = false;
      internal = true;
      description = ''
        Leaves out the refusals of a host that takes a protection away, for the boot tests, whose
        negative controls do that, and for a project that has these refusals itself.
      '';
    };

    install = {
      recoveryKeyFile = mkOption {
        type = types.str;
        description = "Where the install finds the recovery key, which each LUKS device is given a slot for.";
      };
      identitySecretFile = mkOption {
        type = types.str;
        description = "Where the install finds the volume identity secret.";
      };
      leg = mkOption {
        type = types.functionTo types.attrs;
        internal = true;
        readOnly = true;
        default = install.leg;
        defaultText = lib.literalMD "the install key's path and the hooks that enroll the slots";
        description = "A mapping's name to what its disko `luks` content gets at install (lib.disk).";
      };
      rootHook = mkOption {
        type = types.lines;
        internal = true;
        readOnly = true;
        default = install.rootHook;
        defaultText = lib.literalMD "the hook that places the secrets and makes the signing keys";
        description = "What the root filesystem's `postMountHook` in the disko layout must be.";
      };
    };

    audit = {
      storage = mkOption {
        type = types.lines;
        internal = true;
        description = "Shell that prints whether the root's devices are really encrypted, as metrics.";
      };
      extra = mkOption {
        type = types.lines;
        default = "";
        description = "Shell that prints more metrics with the audit's.";
      };
    };

    names = mkOption {
      description = ''
        What the parts are called on the machine. For a project that had this mechanism under names
        of its own: anything here that reaches the initrd changes every machine's boot.
      '';
      default = { };
      type = types.submodule {
        options =
          lib.mapAttrs
            (
              _: default:
              mkOption {
                type = types.str;
                inherit default;
                description = "See `names`.";
              }
            )
            {
              tool = "boot-seal";
              audit = "boot-security-audit";
              metricPrefix = "node";
              runDir = "/run/boot-security";
              stateDir = "/var/lib/boot-security";
              installDir = "/run/boot-security-install";
            };
      };
    };

    sealPackage = mkOption {
      type = types.package;
      internal = true;
      default = sealPackageFor sealText;
      defaultText = lib.literalMD "the seal tool, built from the configured devices and identity";
      description = "The seal tool. Internal: a test mutant replaces it to take one refusal out.";
    };
  };

  config = lib.mkIf cfg.enable {
    # These read the resulting configuration, not intent, so a host that forces one of the
    # controls off fails to evaluate rather than booting without it.
    assertions = map (a: a // { message = "nixosCommon.bootSecurity: ${a.message}"; }) (
      [
        {
          assertion = haveIdentityHash && haveEmergencyHash;
          message = "identity.hash and emergency.passwordHash must be set: generate this host's boot secrets first.";
        }
        {
          assertion = luksDevices != { } && lib.all (lib.hasPrefix "crypt-") (lib.attrNames luksDevices);
          message = "needs at least one LUKS device, each named crypt-*.";
        }
        {
          assertion = lib.all (d: lib.elem tpmOption d.crypttabExtraOpts) (lib.attrValues luksDevices);
          message = "every LUKS device needs ${tpmOption} in its crypttab options, or it can ask for the passphrase before the TPM is there to answer.";
        }
        {
          assertion =
            (!systemdInitrdOptional || config.boot.initrd.systemd.enable)
            && config.boot.initrd.systemd.tpm2.enable;
          message = "boot.initrd.systemd.enable and its tpm2.enable must stay on: the initrd opens each device from its TPM slot.";
        }
        {
          assertion = config.boot.lanzaboote.enable;
          message = "boot.lanzaboote.enable must stay on: no Secure Boot, no PCR 7 to seal to.";
        }
        {
          assertion = lib.all (s: s.randomEncryption.enable) config.swapDevices;
          message = "every swap device needs randomEncryption.";
        }
        {
          # An empty string is a password field that takes no password.
          assertion =
            !haveEmergencyHash
            || (
              builtins.isString config.boot.initrd.systemd.emergencyAccess
              && lib.hasPrefix "$" config.boot.initrd.systemd.emergencyAccess
            );
          message = "initrd emergencyAccess has to be a crypt(3) hash.";
        }
        {
          assertion = !config.boot.loader.systemd-boot.editor;
          message = "the boot menu's editor grants root through init=/bin/sh, so it stays off.";
        }
        {
          assertion = !config.boot.loader.efi.canTouchEfiVariables;
          message = "no NVRAM writes from the bootloader install.";
        }
        {
          # A host that forces its own list drops these without a word.
          assertion = lib.all (p: lib.elem p config.boot.kernelParams) requiredParams;
          message = "boot.kernelParams must keep ${lib.concatStringsSep " and " requiredParams}. Add to the list instead of forcing it.";
        }
        {
          assertion =
            !lib.any (
              p:
              lib.elem p [
                "boot.shell_on_fail"
                "rd.systemd.debug_shell"
                "systemd.debug_shell"
                "rd.systemd.debug_shell=1"
                "systemd.debug_shell=1"
              ]
            ) config.boot.kernelParams;
          message = "boot.kernelParams holds a debug shell: root on the console, with the disk open.";
        }
      ]
      ++ lib.optionals (!cfg.weakened) unweakened
    );

    # ── bootloader ──────────────────────────────────────────────────────────
    # Not touching the NVRAM is what makes an ESP bootable by its removable path, with nothing
    # stale in the firmware's boot order. Lanzaboote reads the editor setting for its loader.conf,
    # and timeout 0 shows the menu only on a key press.
    boot.lanzaboote = {
      enable = true;
      inherit (cfg) pkiBundle configurationLimit;
      extraEfiSysMountPoints = lib.tail cfg.espMounts;
    };
    boot.loader = {
      grub.enable = false;
      systemd-boot.enable = false;
      systemd-boot.editor = false;
      efi.canTouchEfiVariables = false;
      efi.efiSysMountPoint = lib.head cfg.espMounts;
      timeout = 0;
      external.installHook = lib.mkForce guardedHook;
    };
    environment.etc."sbctl/sbctl.conf".text = ''
      keydir: ${cfg.pkiBundle}/keys
      guid: ${cfg.pkiBundle}/GUID
    '';
    environment.systemPackages = [
      pkgs.sbctl
      cfg.sealPackage
    ];

    # A closure that could not unlock, or would not fit the ESP, fails to build.
    system.checks = [
      initrdContents
      (espBudgetFor cfg.espMiB)
    ];
    system.build = {
      inherit
        espBudgetFor
        initrdContents
        auditText
        sealText
        sealPackageFor
        ;
    };

    # ── initrd ──────────────────────────────────────────────────────────────
    boot.kernelParams = cfg.kernelParams ++ requiredParams;

    boot.initrd = {
      kernelModules = [ "dm_crypt" ];
      # No vfat: the initrd mounts no ESP. The firmware and the Lanzaboote stub read it, and the
      # system mounts it in stage 2.
      availableKernelModules = [
        "tpm_tis"
        "tpm_crb"
        "aesni_intel"
        "cryptd"
      ];

      systemd = {
        enable = lib.mkIf systemdInitrdOptional true;
        # Hashed, and never `true`.
        emergencyAccess = lib.mkIf haveEmergencyHash cfg.emergency.passwordHash;
        tpm2.enable = true;
        storePaths = [
          "${pkgs.tpm2-tools}/bin/tpm2_pcrextend"
          "${pkgs.keyutils}/bin/keyctl"
        ];

        # Inside the signed initrd, and never through boot.initrd.secrets: rotating one of those
        # reaches only the next new generation, and a missing file fails every new generation. A
        # public hash needs neither. The secret itself is on the root, which is the point.
        contents."/etc/volume-identity.sha256" = lib.mkIf haveIdentityHash {
          text = cfg.identity.hash + "\n";
        };

        # systemd-cryptsetup says nothing at its usual log level when a TPM slot opens a device:
        # "Volume <name> activated with a LUKS token." is a debug line. Debug costs about 200
        # journal lines a device per boot, and none of them holds the passphrase.
        services."systemd-cryptsetup@" = {
          overrideStrategy = "asDropin";
          environment.SYSTEMD_LOG_LEVEL = "debug";
        };

        # Anyone with the disks can rebuild them, with the same LUKS UUIDs, pool GUID and
        # labels, and a byte copy of the ESP. Secure Boot then happily boots the genuine
        # initrd on a forged root. What they don't have is the secret on the real root, so
        # this looks for it before anything comes from that root: initrd-root-fs.target
        # gates initrd-parse-etc, the /sysroot/nix mount and initrd-find-nixos-closure, and
        # initrd-nixos-activation exec's prepare-root from /sysroot while still in the
        # initrd, with the initrd's keys and network. So "before switch-root" would be too
        # late, which is why the ordering is what it is. Initrd binaries only.
        #
        # Only a verdict halts. A timeout or an I/O error isn't "this is the wrong disk", so
        # the unit has no FailureAction, and a read that fails for any other reason exits 1:
        # that fails initrd-root-fs.target and lands in emergency mode, with SSH recovery
        # still up. The check is what refuses a symlink, a FIFO or the wrong size before it
        # hashes anything, so a FIFO can't hang it either.
        services.volume-identity-check = {
          description = "Refuse a root filesystem that does not hold the volume identity secret";
          unitConfig = {
            DefaultDependencies = false;
            RequiresMountsFor = "/sysroot";
          };
          after = [ "sysroot.mount" ];
          requires = [ "sysroot.mount" ];
          before = [
            "initrd-root-fs.target"
            "initrd-parse-etc.service"
            "initrd-find-nixos-closure.service"
            "initrd-nixos-activation.service"
            "initrd-switch-root.target"
          ];
          requiredBy = [ "initrd-root-fs.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            TimeoutStartSec = "30s";
            StandardOutput = "journal+console";
            StandardError = "journal+console";
          };
          script = ''
            set -o pipefail
            f="/sysroot${cfg.identity.path}"
            want="$(cut -d' ' -f1 /etc/volume-identity.sha256)"
            refuse() { # a definite "wrong disk" verdict: halt
              echo "volume-identity: MISMATCH ($1). Refusing to boot this root." > /dev/console
              echo "volume-identity: MISMATCH ($1). Refusing to boot this root."
              sleep 1
              systemctl halt --force --force
              exit 1
            }
            # stat does not follow a symlink, so a symlinked secret reports "symbolic link",
            # and a FIFO reports "fifo". Only a missing file is a verdict here; an unreadable
            # one (I/O error) is not.
            if ! st="$(stat -c '%F:%s' -- "$f" 2>&1)"; then
              case "$st" in
                *"No such file"*) refuse "secret missing" ;;
                *) echo "volume-identity: UNREADABLE ($st). Not a verdict; failing to emergency."; exit 1 ;;
              esac
            fi
            [ "$st" = "regular file:64" ] || refuse "wrong type or size: $st"
            got="$(sha256sum < "$f" | cut -d' ' -f1)" \
              || { echo "volume-identity: UNREADABLE (read failed). Not a verdict; failing to emergency."; exit 1; }
            [ "$got" = "$want" ] && { echo "volume-identity: OK"; exit 0; }
            refuse "hash differs"
          '';
        };

        # Under enforcing Secure Boot a failed /sysroot mount lands in emergency mode in the
        # genuine initrd, with PCR 7 intact. Whoever gets a shell there can ask the TPM for
        # the real disk key, and the emergency password's hash is on the ESP for anyone to
        # crack. So PCR 7 is extended before any shell can start, and the TPM refuses to
        # unseal for the rest of the boot. The next boot is unattended again.
        #
        # requiredBy, so a burn that fails (no TPM to reach) keeps the local shell from
        # starting: recovery is then initrd SSH, which stays up. wants as well as after,
        # because emergency mode isolates, and a failure early enough not to have pulled in
        # the TPM's chain must still pull it in. The marker in /run outlives switch-root, so
        # stage 2 and the seal tool know the binding only looks broken this boot, and
        # must not be resealed to the burned value.
        services.emergency-pcr-burn = {
          description = "Extend PCR 7 so the TPM refuses to unseal for the rest of this boot";
          unitConfig.DefaultDependencies = false;
          wants = [
            "systemd-modules-load.service"
            "tpm2.target"
          ];
          after = [
            "systemd-modules-load.service"
            "tpm2.target"
          ];
          before = [
            "emergency.service"
            "rescue.service"
          ];
          requiredBy = [
            "emergency.service"
            "rescue.service"
          ];
          environment.TPM2TOOLS_TCTI = "device:/dev/tpmrm0";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            TimeoutStartSec = "30s";
            StandardOutput = "journal+console";
            StandardError = "journal+console";
          };
          script = ''
            i=0
            while [ ! -e /dev/tpmrm0 ] && [ "$i" -lt 20 ]; do sleep 1; i=$((i + 1)); done
            ${pkgs.tpm2-tools}/bin/tpm2_pcrextend 7:sha256=0000000000000000000000000000000000000000000000000000000000000000
            mkdir -p ${cfg.names.runDir}
            : > ${burnMarker}
            echo "emergency-pcr-burn: PCR 7 burned for this boot"
          '';
        };

        # A typed passphrase is cached as a `user cryptsetup` key in root's keyring, which is
        # how one answer opens both legs, and it stays there for about two minutes into
        # stage 2. Nothing in stage 2 needs it. `keyctl purge` searches only the caller's
        # session keyring tree, and a service gets a private session keyring by default,
        # which would make this a silent no-op. KeyringMode=shared links root's user keyring
        # into it.
        services.initrd-keyring-purge = {
          description = "Remove the cached LUKS passphrase from root's keyring";
          unitConfig.DefaultDependencies = false;
          after = [
            "cryptsetup.target"
            "initrd-fs.target"
          ];
          before = [
            "initrd.target"
            "initrd-cleanup.service"
          ];
          wantedBy = [ "initrd.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            KeyringMode = "shared";
          };
          script = "${pkgs.keyutils}/bin/keyctl purge user cryptsetup || true";
        };
      };
    };

    # ── swap ────────────────────────────────────────────────────────────────
    # A random-key swap device gets its mapping from a oneshot service nixpkgs generates,
    # and with its disk gone that service fails. nofail covers the swap unit and not the
    # service, so a node on one good disk would carry a failed unit, every switch would
    # report it, and a pull deploy would count every closure as failed on an otherwise
    # healthy node. This leaves the swap device's own job to time out quietly under nofail.
    systemd.services =
      lib.listToAttrs (
        map (
          sw:
          lib.nameValuePair "mkswap-${sw.deviceName}" {
            unitConfig.ConditionPathExists = sw.device;
          }
        ) (lib.filter (sw: sw.randomEncryption.enable) config.swapDevices)
      )
      // {
        # nixpkgs points this unit at the ESP with SYSTEMD_ESP_PATH
        # (nixos/modules/system/boot/loader/efi.nix), and bootctl takes a path given that way
        # without checking it is an ESP at all. The ESPs are nofail, so local-fs.target, all
        # the unit waits for, does not wait for their mounts: started while /boot was still
        # being mounted, it wrote loader/random-seed into the root under the mountpoint
        # (boot-degraded, esp-unmounted-guard), and on a node whose first ESP is gone it did
        # so every boot. So it waits for that mount's job, done or failed, and runs only if the
        # ESP is mounted then. It writes the first ESP only; the second needs nothing here.
        systemd-boot-random-seed = {
          after = [ "${utils.escapeSystemdPath (lib.head cfg.espMounts)}.mount" ];
          unitConfig.ConditionPathIsMountPoint = lib.head cfg.espMounts;
        };
        ${cfg.names.audit} = {
          description = "Audit boot security state (metrics)";
          # Once at boot as well as on the timer. The metrics are in /var/lib and outlive a
          # reboot, so until this runs, node_exporter would serve what the last boot found. Before
          # node_exporter, so that it never does. Not after the ESP mounts: a missing disk's would
          # hold multi-user.target for its device timeout.
          wantedBy = [ "multi-user.target" ];
          after = [ "cryptsetup.target" ];
          before = [ "prometheus-node-exporter.service" ];
          # Every bind runs it too: systemd's limit of five starts in ten seconds would leave the
          # metrics showing what was there before.
          unitConfig.StartLimitIntervalSec = 0;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = pkgs.writeShellScript cfg.names.audit auditText;
          };
        };
      };
    systemd.timers.${cfg.names.audit} = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "5min";
      };
    };
  };
}
