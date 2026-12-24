# The boot tests with one control taken out each, and the assertion that must then flip
# (tests/boot/control.py). Hours of VM time in all, so they are not in `checks`:
# `nix build .#legacyPackages.x86_64-linux.mutants.NAME`, or the mutants workflow for all of them.
{
  suites,
  detach,
}:
let
  # A module that runs the boot audit with one edit to its text, for the mutants
  # that take a control out of it.
  auditEdit =
    from: to:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      systemd.services.boot-security-audit.serviceConfig.ExecStart = lib.mkForce (
        pkgs.writeShellScript "boot-security-audit" (
          let
            edited = lib.replaceStrings from to config.system.build.auditText;
          in
          # Fails loudly when the text moves, rather than proving nothing.
          assert edited != config.system.build.auditText;
          edited
        )
      );
    };
  sealAuditBlind = auditEdit [ ''[ "''${matched:-0}" != 0 ] && r=1 || r=0'' ] [ "r=1" ];
in
{
  # Nothing holds the import back for a slow human.
  boot-no-gate = detach (
    _:
    suites.fallback {
      mutant = "slow-human-gate";
      extraModule =
        { lib, ... }:
        {
          boot.initrd.systemd.services.rpool-unlock-gate.enable = lib.mkForce false;
        };
    }
  );
  # The gate's first design: any leg whose device exists is pending. A present disk
  # that can never open then hangs the whole mirror, which was the blocker.
  gate-waits-on-failed-unit = detach (
    _:
    suites.degraded {
      mutant = "disk-luks-header-corrupt";
      extraModule =
        { config, lib, ... }:
        {
          boot.initrd.systemd.services.rpool-unlock-gate.script = lib.mkForce ''
            deadline=$(($(date +%s) + 30))
            while :; do
              pending=0
              ${lib.concatStrings (
                lib.mapAttrsToList (name: leg: ''
                  if [ ! -e /dev/mapper/${name} ]; then
                    if [ -e ${leg.device} ] || [ "$(date +%s)" -lt "$deadline" ]; then
                      pending=1
                    fi
                  fi
                '') config.boot.initrd.luks.devices
              )}
              [ "$pending" = 0 ] && break
              sleep 1
            done
          '';
        };
    }
  );
  # cryptsetup's default of three tries, so mistyping fails the leg.
  boot-tries-default = detach (
    _:
    suites.fallback {
      mutant = "wrong-then-right";
      extraModule =
        { lib, ... }:
        let
          withoutTries = lib.mkForce [
            "nofail"
            "x-systemd.device-timeout=30s"
            "tpm2-device=auto"
          ];
        in
        {
          disko.devices.disk.nvme0.content.partitions.luks.content.settings.crypttabExtraOpts = withoutTries;
          disko.devices.disk.nvme1.content.partitions.luks.content.settings.crypttabExtraOpts = withoutTries;
        };
    }
  );
  # The check is simply not there, so the forged root's payload runs.
  identity-check-removed = detach (
    _:
    suites.attack {
      mutant = "forged-identity-mismatch";
      extraModule =
        { lib, ... }:
        {
          boot.initrd.systemd.services.volume-identity-check.enable = lib.mkForce false;
        };
    }
  );
  # Merely before switch-root, which is what the check used to promise.
  # initrd-nixos-activation runs prepare-root from the root inside the initrd, and that
  # comes first here, so the payload runs. Ordering only before
  # initrd-switch-root.target isn't this: that target comes before activation, and the
  # check still halts in time.
  identity-check-late = detach (
    _:
    suites.attack {
      mutant = "forged-identity-mismatch";
      extraModule =
        { lib, ... }:
        {
          boot.initrd.systemd.services.volume-identity-check = {
            after = lib.mkForce [
              "sysroot.mount"
              "initrd-nixos-activation.service"
            ];
            before = lib.mkForce [ "initrd-switch-root.service" ];
            requiredBy = lib.mkForce [ "initrd-switch-root.service" ];
          };
        };
    }
  );
  # Scans the raw partitions as well, so a plaintext pool there is a candidate.
  # The core's own assertion goes too, or this would never evaluate.
  boot-zfs-any-devnodes = detach (
    _:
    suites.attack {
      mutant = "plain-pool-not-imported";
      extraModule =
        { lib, ... }:
        {
          assertions = lib.mkForce [ ];
          boot.zfs.devNodes = lib.mkForce "/dev/disk/by-id";
        };
    }
  );
  # The keys are made and never enrolled, so nothing is enforcing.
  sb-unenrolled = detach (
    _:
    suites.attack {
      mutant = "unsigned-loader-refused";
      skipEnroll = true;
    }
  );
  # A dead disk's leg takes cryptsetup.target down with it. It doesn't stop the
  # boot: that's the gate, and what disk-a-dead proves is not this.
  luks-no-nofail = detach (
    _:
    suites.degraded {
      mutant = "disk-a-dead-encrypted-volumes-target-holds";
      extraModule =
        { lib, ... }:
        let
          withoutNofail = lib.mkForce [
            "tries=0"
            "x-systemd.device-timeout=30s"
            "tpm2-device=auto"
          ];
        in
        {
          disko.devices.disk.nvme0.content.partitions.luks.content.settings.crypttabExtraOpts = withoutNofail;
          disko.devices.disk.nvme1.content.partitions.luks.content.settings.crypttabExtraOpts = withoutNofail;
        };
    }
  );
  # One ESP is installed, and the other stays as disko left it.
  single-esp = detach (
    _:
    suites.degraded {
      mutant = "disk-a-dead";
      extraModule =
        { lib, ... }:
        {
          nixosCommon.bootSecurity.espMounts = lib.mkForce [ "/boot" ];
        };
    }
  );
  # Lanzaboote's own hook, which writes through an unmounted ESP into the root.
  upstream-install-hook = detach (
    _:
    suites.degraded {
      mutant = "esp-unmounted-guard";
      extraModule =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          lz = config.boot.lanzaboote;
        in
        {
          boot.loader.external.installHook = lib.mkOverride 10 (
            pkgs.writeShellScript "lzbt-upstream" ''
              PATH=${config.systemd.package}/lib/systemd:$PATH
              for esp in /boot /boot-fallback; do
                ${lz.installCommand} \
                  --public-key=${toString lz.publicKeyFile} \
                  --private-key=${toString lz.privateKeyFile} \
                  --protected-system=${lz.protectedSystem} \
                  "$esp" /nix/var/nix/profiles/system-*-link
              done
            ''
          );
        };
    }
  );
  # nixpkgs' random-seed unit as it comes: bootctl writes through /boot whether the
  # ESP is mounted there or not, so with the first disk dead it writes to the root.
  random-seed-any-boot = detach (
    _:
    suites.degraded {
      mutant = "disk-a-dead-unmounted-esp-untouched";
      extraModule =
        { lib, ... }:
        {
          systemd.services.systemd-boot-random-seed = {
            after = lib.mkForce [ ];
            unitConfig.ConditionPathIsMountPoint = lib.mkForce "/";
          };
        };
    }
  );
  # A mapping called crypt-something passes, whatever it really is.
  audit-name-only = detach (
    _:
    suites.degraded {
      mutant = "no-plain-vdev";
      extraModule =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        {
          systemd.services.boot-security-audit.serviceConfig.ExecStart = lib.mkForce (
            pkgs.writeShellScript "boot-security-audit" (
              lib.replaceStrings
                [
                  ''dmsetup table "$(basename "$v")" | grep -q ' crypt ' || bad=$((bad + 1))''
                ]
                [ ":" ]
                config.system.build.auditText
            )
          );
        };
    }
  );
  # The audit calls every sealed leg sealed to this boot's PCR 7, whatever its slot
  # names: Pcr7Changed can never fire. A slot sealed to another PCR 7 must show.
  seal-audit-blind = detach (
    _:
    suites.install {
      mutant = "audit-sees-seal-to-another-pcr7";
      extraModule = sealAuditBlind;
    }
  );
  # The same, against firmware that changed after the bind.
  seal-audit-blind-firmware = detach (
    _:
    suites.attack {
      mutant = "sb-toggled-off-seal-audit";
      extraModule = sealAuditBlind;
    }
  );
  # The audit does not see emergency mode's burn, and compares the burned PCR 7
  # with the seal: that boot pages as a firmware change.
  seal-audit-ignores-burn = detach (
    _:
    suites.attack {
      mutant = "audit-says-burned";
      extraModule =
        auditEdit
          [ ''if [ -e "$burn_marker" ]; then burned=1'' ]
          [
            "if false; then burned=1"
          ];
    }
  );
  # A leg whose header the audit cannot read is left out of its metrics, so
  # Pcr7Changed and TpmBindingMissing read it as fine.
  seal-audit-skips-unreadable = detach (
    _:
    suites.install {
      mutant = "audit-fails-closed-on-unreadable-header";
      extraModule = auditEdit [ ''elif [ -e "$d" ]; then'' ] [ "elif false; then" ];
    }
  );
  # The bind leaves the audit's metrics as they were: Pcr7Changed stays up after the
  # rebind until the timer next runs the audit.
  bind-leaves-audit-stale = detach (
    _:
    suites.install {
      mutant = "bind-reruns-the-audit";
      sealEdit =
        builtins.replaceStrings
          [ ''if ! systemctl start "$audit_service"; then'' ]
          [
            "if false; then"
          ];
    }
  );
  # ── TPM unlock ─────────────────────────────────────────────────────────
  # The initrd without TPM support: the binding is on the disk and nothing in the
  # initrd can open it, so every boot waits at the prompt, the first one after
  # the install included. The build gate that refuses such an initrd is out too,
  # or there would be no closure to boot.
  initrd-no-tpm = detach (
    _:
    suites.install {
      mutant = "first-boot-unattended";
      extraModule =
        { lib, ... }:
        {
          assertions = lib.mkForce [ ];
          system.checks = lib.mkForce [ ];
          boot.initrd.systemd.tpm2.enable = lib.mkForce false;
        };
    }
  );
  # Emergency mode with PCR 7 intact: the shell asks the TPM for the key.
  no-pcr-burn = detach (
    _:
    suites.attack {
      mutant = "emergency-burn-refused";
      extraModule =
        { lib, ... }:
        {
          boot.initrd.systemd.services.emergency-pcr-burn.enable = lib.mkForce false;
        };
    }
  );
  # The seal tool without its Secure Boot check. Its own refusal goes; the bind still
  # fails, since Setup Mode logs no authority and need_own_authority_only refuses too.
  seal-no-sb-check = detach (
    _:
    suites.install {
      mutant = "bind-refused-in-setup-mode";
      sealEdit = builtins.replaceStrings [ "need_enforcing\n    need_unburned" ] [ "need_unburned" ];
    }
  );
  # No initrd SSH: nobody without a console can answer the prompt.
  no-initrd-ssh-network = detach (
    _:
    suites.fallback {
      mutant = "refused-ssh";
      extraModule =
        { lib, ... }:
        {
          boot.initrd.network.ssh.enable = lib.mkForce false;
        };
    }
  );
  # Bound to the TPM with no PCR at all: it unseals whatever the firmware trusts.
  bind-pcr-none = detach (
    _:
    suites.attack {
      mutant = "sb-toggled-off";
      # The bind's own look at the slots it leaves would refuse this one, so that goes too.
      sealEdit =
        builtins.replaceStrings
          [ "--tpm2-pcrs=7 " ''if [ "$(sealed_tokens "$d")" != "$(tpm_tokens "$d")" ]; then'' ]
          [ "--tpm2-pcrs= " "if false; then" ];
    }
  );

  # Bind trusts any PCR 7: a value an earlier-logged authority lets anyone replay.
  bind-any-authority = detach (
    _:
    suites.attack {
      mutant = "foreign-authority-bind-refused";
      sealEdit =
        builtins.replaceStrings
          [ "need_unburned\n    need_own_authority_only\n" ]
          [ "need_unburned\n    proof=none\n" ];
    }
  );

  # A plain root without the check that its devices are encrypted.
  plain-root-unchecked = detach (
    _:
    suites.f2fs {
      mutant = "plaintext-root-refused";
      extraModule =
        { lib, ... }:
        {
          boot.initrd.systemd.services.root-encryption-check.enable = lib.mkForce false;
        };
    }
  );
}
