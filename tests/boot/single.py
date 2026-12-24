# A machine with one disk, from install to sealed, and what someone with that disk can do. The
# mechanism is the mirror's, whose tests go deeper; these are the parts a plain root changes.
OK = re.compile(r"root-encryption: OK")
NOT_ENCRYPTED = re.compile(r"root-encryption: NOT ENCRYPTED")
MISMATCH = re.compile(r"volume-identity: MISMATCH")
ATTACKER = "the-attackers-own-passphrase"
# Longer than systemd's 90 seconds for a device to appear: the mapping does not exist until
# somebody has typed.
SLOW_HUMAN_SECONDS = 130
LUKS = "/dev/disk/by-partlabel/disk-main-luks"
OTHER_DISK = "/dev/disk/by-id/virtio-disk-b"


def unattended(disks, firmware):
    booted, took = boot_unattended(disks, firmware)
    opened = tpm_opened_legs() if booted else []
    detail = f"stage 2: {booted} after {took:.0f}s, opened by the TPM: {opened}"
    target.log(detail)
    return booted and opened == sorted(LUKS_DEVICES), detail


def plain_devices():
    target.succeed("systemctl start boot-security-audit.service")
    text = target.succeed("cat /var/lib/prometheus-node-exporter-text/boot_audit.prom")
    found = re.search(r"^node_root_plain_devices (\d+)$", text, re.M)
    return found.group(1) if found else text


def halted_without_switching(regex, timeout=180):
    """Whether the console said this and the machine then stopped, never leaving the initrd."""
    said = wait_console(target, regex, timeout)
    halted = said is not None and wait_console(target, HALTED, 60) is not None
    switched = console_seen(target, SWITCHED)
    return said is not None and halted and not switched, (
        f"said: {said is not None}, halted: {halted}, switched root: {switched}\n"
        + "\n".join(target.full_console_log[-20:])
    )


def sealed_from_install(firmware):
    """The install, then Setup Mode, enrolled, bound and unattended."""
    disks = new_case()
    ok, detail = unattended(disks, firmware)
    control("first-boot-unattended", ok, detail)
    target.wait_for_unit("multi-user.target")
    journal = target.succeed("journalctl -b -o cat")
    control(
        "both-checks-ran",
        "volume-identity: OK" in journal
        # The mutant without the second check goes on to where that matters.
        and ("root-encryption: OK" in journal or MUTANT == "plaintext-root-refused"),
        "\n".join(line for line in journal.splitlines() if "volume-identity" in line or "root-encryption" in line),
    )
    control("audit-clean", plain_devices() == "0", plain_devices())
    rc, out = bind()
    control("bind-refused-in-setup-mode", rc != 0 and "refusing: SecureBoot=0 SetupMode=1" in out, out)
    rc, out = target.execute("boot-seal enroll 2>&1")
    control("enroll", rc == 0 and efi_flag("SetupMode") == "0", out)
    power_off()

    ok, detail = unattended(disks, firmware)
    control("enforcing", ok and enforcing(), detail)
    rc, out = bind(passphrase="")
    control(
        "bind",
        rc == 0
        and set(sealed_tokens().values()) == {1}
        and set(tpm_tokens().values()) == {1}
        and recovery_key_opens(),
        f"rc={rc} {tpm_tokens()} {sealed_tokens()}\n{out}",
    )
    power_off()

    ok, detail = unattended(disks, firmware)
    control("sealed-boot-unattended", ok and enforcing(), detail)
    rc, out = target.execute("boot-seal check 2>&1")
    control("seal-check", rc == 0, out)
    target.wait_for_unit("multi-user.target")
    failed = target.succeed("systemctl list-units --state=failed --no-legend --plain").strip()
    control("no-failed-units", failed == "", failed)
    # Memory's contents must not reach the disk in the clear.
    swap = target.succeed("lsblk -n -o TYPE $(swapon --show=NAME --noheadings --raw)").split()
    control("swap-encrypted", swap[:1] == ["crypt"], str(swap))
    power_off()
    time.sleep(2)
    return freeze(disks)


def changed_firmware_needs_the_recovery_key(bound, firmware):
    """PCR 7 is another value: the TPM refuses, and the prompt waits for a slow person."""
    disks = new_case(base=bound)
    boot(disks, firmware=refusing_firmware(firmware))
    asked = next_prompt(target, 0, 60)
    control("asks-when-the-tpm-refuses", asked is not None, "no prompt")
    time.sleep(SLOW_HUMAN_SECONDS)
    control(
        "slow-human",
        type_until_stage2(target, serial()) and tpm_opened_legs() == [],
        "\n".join(target.full_console_log[-20:]),
    )
    power_off()


def forged_disk_refused(bound, firmware):
    """The disk replaced by one the attacker can open: same names, their own passphrase, and a
    root of theirs. They can type it at the prompt, and the machine must stop there."""
    disks = new_case(base=bound)
    installer_up(disks)
    installer.succeed(
        f"printf %s {ATTACKER} | cryptsetup luksFormat -q --type luks2 --pbkdf pbkdf2 --key-file - {LUKS}",
        f"printf %s {ATTACKER} | cryptsetup open --key-file - {LUKS} crypt-root",
        MKFS + " /dev/mapper/crypt-root",
        "mkdir -p /mnt && mount /dev/mapper/crypt-root /mnt",
        *([f"btrfs subvolume create /mnt/{v}" for v in ("@", "@nix")] if FORMAT == "btrfs" else []),
        "umount /mnt; cryptsetup close crypt-root",
    )
    installer.shutdown()
    boot(disks, firmware=new_firmware(firmware))
    answered = type_until_console(target, serial(), ATTACKER, MISMATCH, 120)
    ok, detail = halted_without_switching(MISMATCH, 5)
    control("forged-disk-refused", answered and ok, detail)
    power_off()


def plaintext_root_refused(bound, firmware):
    """A root in the clear that holds everything else a real one does, the identity secret
    included, so that only this check stands in its way. The entry that mounts it is signed: a
    stand-in for whatever might make the initrd mount such a device."""
    disks = new_case(base=bound)
    installer_up(disks)
    installer.succeed(
        f"{MKFS} {OTHER_DISK}",
        f"mkdir -p /mnt && mount {OTHER_DISK} /mnt",
        *([f"btrfs subvolume create /mnt/{v}" for v in ("@", "@nix")] if FORMAT == "btrfs" else []),
        f"install -D -m 0400 /dev/null /mnt/{SUBVOLUME}{IDENTITY_PATH}",
        f"printf %s '{IDENTITY_SECRET}' > /mnt/{SUBVOLUME}{IDENTITY_PATH}",
        "umount /mnt",
    )
    installer.shutdown()
    select_entry(disks, "plainroot")
    boot(disks, firmware=new_firmware(firmware))
    ok, detail = halted_without_switching(NOT_ENCRYPTED)
    control("plaintext-root-refused", ok, detail)
    power_off()


def btrfs_twin_not_used(bound, firmware):
    """A plaintext disk with the root's own filesystem and device IDs, and a newer generation:
    btrfs goes by those when it assembles a filesystem. Whether the boot goes on or stops, nothing
    of the twin's may be in it."""
    disks = new_case(base=bound)
    boot(disks, firmware=new_firmware(firmware))
    control("twin-first-boot", wait_stage2(target, 120), "no boot")
    fsid = target.succeed("btrfs inspect-internal dump-super /dev/mapper/crypt-root | awk '$1 == \"fsid\" {print $2}'").strip()
    device = target.succeed(
        "btrfs inspect-internal dump-super /dev/mapper/crypt-root | awk '$1 == \"dev_item.uuid\" {print $2}'"
    ).strip()
    power_off()
    installer_up(disks)
    installer.succeed(
        f"mkfs.btrfs -q -f -U {fsid} --device-uuid {device} {OTHER_DISK}",
        f"mkdir -p /mnt && mount {OTHER_DISK} /mnt",
        "btrfs subvolume create /mnt/@ && btrfs subvolume create /mnt/@nix",
        "touch /mnt/@/TWIN",
        "for i in $(seq 2000); do touch /mnt/@/f; sync -f /mnt; done",
        "umount /mnt",
    )
    twin = installer.succeed(f"btrfs inspect-internal dump-super {OTHER_DISK} | awk '$1 == \"generation\" {{print $2}}'").strip()
    installer.shutdown()
    boot(disks, firmware=new_firmware(firmware))
    booted = wait_stage2(target, 150)
    if booted:
        used = target.execute("test -e /TWIN")[0] == 0
        plain = plain_devices()
        ok, detail = not used and plain == "0", f"booted; twin's file there: {used}, plain devices: {plain}"
    else:
        ok = not console_seen(target, SWITCHED)
        detail = "did not boot\n" + "\n".join(target.full_console_log[-20:])
    target.log(f"btrfs twin (generation {twin}): {detail}")
    control("btrfs-twin-not-used", ok, detail)
    power_off()


def btrfs_plain_member_refused(bound, firmware):
    """The same filesystem spread over a second device that is not encrypted, as an operator could
    do by mistake: the audit says so at once, and the next boot refuses it."""
    disks = new_case(base=bound)
    boot(disks, firmware=new_firmware(firmware))
    control("member-first-boot", wait_stage2(target, 120), "no boot")
    before = plain_devices()
    target.succeed(f"btrfs device add -f {OTHER_DISK} /")
    after = plain_devices()
    control("audit-sees-a-plain-member", before == "0" and int(after) >= 1, f"{before} then {after}")
    power_off()
    boot(disks, firmware=new_firmware(firmware))
    ok, detail = halted_without_switching(NOT_ENCRYPTED)
    control("btrfs-plain-member-refused", ok, detail)
    power_off()


def main():
    firmware = new_firmware()
    provision(firmware=firmware, keep_install_slots=True)
    bound = sealed_from_install(firmware)
    # First: the mutant without the check is about this one.
    plaintext_root_refused(bound, firmware)
    changed_firmware_needs_the_recovery_key(bound, firmware)
    forged_disk_refused(bound, firmware)
    if FORMAT == "btrfs":
        btrfs_twin_not_used(bound, firmware)
        btrfs_plain_member_refused(bound, firmware)
