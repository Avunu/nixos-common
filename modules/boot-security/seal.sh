# boot-seal: what an operator runs on the machine to enroll its Secure Boot keys and to seal
# each LUKS device to the TPM. Its job is mostly refusing: anything that would seal the disk
# key to a PCR 7 someone else can reproduce.
#
# Set above this line by default.nix: tool, audit_service, devices, identity_path,
# identity_hash, burn_marker, proof_file, db_cert, token_plugins, microsoft, and the functions storage_status and enroll_with_microsoft.
event_log=/sys/kernel/security/tpm0/binary_bios_measurements
pcr7_file=/sys/class/tpm/tpm0/pcr-sha256/7
db_var=/sys/firmware/efi/efivars/db-d719b2cb-3d3a-4596-a3bc-dad00e67656f

efi_flag() {
  local f="/sys/firmware/efi/efivars/$1-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  if [ -e "$f" ]; then od -An -tu1 -j4 -N1 "$f" | tr -d ' '; else echo -1; fi
}

need_enforcing() {
  local sb sm
  sb=$(efi_flag SecureBoot)
  sm=$(efi_flag SetupMode)
  if [ "$sb" != 1 ] || [ "$sm" != 0 ]; then
    echo "refusing: SecureBoot=$sb SetupMode=$sm. Binding here seals to a PCR 7 anyone can reproduce." >&2
    exit 1
  fi
}

need_identity() {
  if [ ! -f "$identity_path" ] || [ -L "$identity_path" ]; then
    echo "refusing: no identity file" >&2
    exit 1
  fi
  if [ "$(sha256sum < "$identity_path" | cut -d' ' -f1)" != "$identity_hash" ]; then
    echo "refusing: identity file does not match the configured hash" >&2
    exit 1
  fi
}

# Emergency mode extended PCR 7 for this boot (emergency-pcr-burn writes the marker, and
# /run survives switch-root). A seal taken now binds to the burned value: it passes its
# own check, fails every normal boot, and is released by any later burn. So refuse.
need_unburned() {
  if [ -e "$burn_marker" ]; then
    echo "refusing: PCR 7 was burned this boot (the node went through emergency mode). The binding is fine; reboot, then retry." >&2
    exit 1
  fi
}

# --device DEV, else every configured leg that is really LUKS, with a loud warning for
# the rest. A node with one dead leg must still rebind and check its survivor, so this
# is never all-or-nothing.
selected=()
select_devices() {
  local want=${1:-} d
  selected=()
  for d in "${devices[@]}"; do
    if [ -n "$want" ] && [ "$d" != "$want" ]; then continue; fi
    if [ -e "$d" ] && cryptsetup isLuks "$d" 2>/dev/null; then
      selected+=("$d")
    else
      echo "WARNING: $d is absent or not LUKS, skipping it. A mirror is degraded without it." >&2
    fi
  done
  if [ "${#selected[@]}" = 0 ]; then
    echo "refusing: no usable LUKS device" >&2
    exit 1
  fi
}

# Under enforcing Secure Boot the firmware logs into PCR 7, once per boot, each db entry
# that let an image run (EDK2's measure-once rule). If something other than this node's
# own cert was logged first, say an option ROM signed by the Microsoft UEFI CA on a node
# enrolled with --microsoft, then any other binary that entry lets run adds nothing new
# to PCR 7. If it runs unsigned code, that code can extend PCR 7 with our cert's event,
# which anyone can compute from the public db, and reach the genuine value without our
# initrd ever running. So a seal is only taken when the event log shows this node's cert
# as the only certificate authority in PCR 7. An image allowed by its own hash (sbctl
# --tpm-eventlog enrolls option ROMs that way) lets only that image run, so a hash entry
# is accepted. The log has to replay to the PCR 7 the TPM holds, or it describes
# something else. A log that can't be read, or doesn't replay, is not a pass: then db
# has to show that nothing but this node's own key could have let anything run.
need_own_authority_only() {
  local yaml own replayed="" actual kind value data subject seen=0 foreign=()
  if ! yaml=$(tpm2_eventlog "$event_log" 2>&1); then
    echo "The TPM event log ($event_log) can't be read: ${yaml##*$'\n'}. Checking db instead." >&2
    need_db_own_only
    proof=db
    return
  fi
  if ! own=$(openssl x509 -in "$db_cert" -outform DER | od -An -v -tx1 | tr -d ' \n') || [ -z "$own" ]; then
    echo "refusing: cannot read this node's db certificate ($db_cert)" >&2
    exit 1
  fi
  # tpm2_eventlog prints an authority's VariableData as hex: a 16-byte SignatureOwner,
  # then the certificate (or the hash) that matched.
  while read -r kind value; do
    case "$kind" in
      AUTH)
        data=${value:32}
        if [ "$data" = "$own" ]; then
          seen=1
        elif [ "${#data}" != 64 ]; then
          subject=$(printf '%s' "$data" | tr a-f A-F | basenc --base16 -d 2>/dev/null \
            | openssl x509 -inform DER -noout -subject 2>/dev/null) || subject="an entry that is not a certificate"
          foreign+=("$subject")
        fi
        ;;
      PCR7) replayed=$value ;;
    esac
  done < <(printf '%s\n' "$yaml" | awk '
    /^- EventNum:/ { pcr = ""; type = "" }
    /^  PCRIndex:/ { pcr = $2 }
    /^  EventType:/ { type = $2 }
    /^    VariableData:/ && pcr == "7" && type == "EV_EFI_VARIABLE_AUTHORITY" { gsub(/"/, "", $2); print "AUTH", $2 }
    /^pcrs:/ { inpcrs = 1; next }
    inpcrs && /^  [A-Za-z0-9_]+:/ { bank = $1; next }
    inpcrs && bank == "sha256:" && $1 == "7" { v = $3; sub(/^0x/, "", v); print "PCR7", tolower(v) }
  ')
  actual=$(tr A-F a-f < "$pcr7_file" | tr -d ' \n')
  if [ "$replayed" != "$actual" ]; then
    # Firmware that writes a Final Events table Linux can't parse hands the kernel a
    # log of a few events ("[Firmware Bug]: Failed to parse event in TPM Final Events
    # Log": ASRock Rack's AMI boards, OVH's Advance servers). It names no authority,
    # so ask the other question: whether any authority but ours could have let
    # anything run at all.
    echo "The TPM event log replays PCR 7 to '$replayed', and the TPM holds $actual: it can't say which authority verified this boot. Checking db instead." >&2
    need_db_own_only
    proof=db
    return
  fi
  if [ "${#foreign[@]}" != 0 ]; then
    printf 'PCR 7 records a Secure Boot authority other than this node'"'"'s own: %s\n' "${foreign[@]}" >&2
    echo "refusing: whatever else that authority lets run can replay PCR 7 to this value. Enroll with $tool enroll (--tpm-eventlog, not --microsoft), or find what loads under it." >&2
    exit 1
  fi
  if [ "$seen" != 1 ]; then
    echo "refusing: the event log does not show this node's db certificate verifying the boot path" >&2
    exit 1
  fi
  proof=event-log
}

# The same question as need_own_authority_only's, answered from db rather than the log.
# Under enforcing Secure Boot, only a db entry lets an image run: a certificate lets
# whatever it signed, a SHA-256 hash that one image. A db of this node's certificate
# and hashes leaves no authority anyone else holds, so no foreign code can run before
# our stub to replay PCR 7; and PCR 7 measures db itself, so a db changed later is a
# PCR 7 this seal does not open. What it gives up is the log's word on which entry
# verified this boot. Any other entry, or a db that can't be
# read or parsed, is a refusal.
need_db_own_only() {
  local hex own pos type lsize hsize ssize body end s data certs=0 hashes=0 foreign=()
  # GUIDs as the firmware stores them (the first three fields little-endian).
  local x509=a159c0a5e494a74a87b5ab155c2bf072 sha256=2616c4c14c509240aca941f936934328
  le32() { echo $((16#${1:6:2}${1:4:2}${1:2:2}${1:0:2})); }
  if [ ! -r "$db_var" ] || ! hex=$(tail -c +5 "$db_var" | od -An -v -tx1 | tr -d ' \n') || [ -z "$hex" ]; then
    echo "refusing: cannot read db ($db_var)" >&2
    exit 1
  fi
  if ! own=$(openssl x509 -in "$db_cert" -outform DER | od -An -v -tx1 | tr -d ' \n') || [ -z "$own" ]; then
    echo "refusing: cannot read this node's db certificate ($db_cert)" >&2
    exit 1
  fi
  pos=0
  while [ "$pos" -lt "${#hex}" ]; do
    # EFI_SIGNATURE_LIST: type, list size, header size, signature size, header, entries.
    if [ $((pos + 56)) -gt "${#hex}" ]; then
      echo "refusing: db ends inside a signature list header" >&2
      exit 1
    fi
    type=${hex:pos:32}
    lsize=$(le32 "${hex:pos+32:8}")
    hsize=$(le32 "${hex:pos+40:8}")
    ssize=$(le32 "${hex:pos+48:8}")
    body=$((pos + 56 + hsize * 2))
    end=$((pos + lsize * 2))
    if [ "$ssize" -le 16 ] || [ "$end" -gt "${#hex}" ] || [ "$body" -gt "$end" ] \
      || [ $(((end - body) % (ssize * 2))) != 0 ]; then
      echo "refusing: db holds a signature list that does not parse" >&2
      exit 1
    fi
    for ((s = body; s < end; s += ssize * 2)); do
      # Each entry: a 16-byte owner GUID, then the certificate or the hash.
      data=${hex:s+32:(ssize-16)*2}
      case "$type" in
        "$x509")
          if [ "$data" = "$own" ]; then
            certs=$((certs + 1))
          else
            foreign+=("$(printf '%s' "$data" | tr a-f A-F | basenc --base16 -d 2>/dev/null \
              | openssl x509 -inform DER -noout -subject 2>/dev/null || echo 'a certificate that does not parse')")
          fi
          ;;
        "$sha256") hashes=$((hashes + 1)) ;;
        *) foreign+=("an entry of type $type") ;;
      esac
    done
    pos=$end
  done
  if [ "${#foreign[@]}" != 0 ]; then
    printf 'db trusts an authority other than this node'"'"'s own: %s\n' "${foreign[@]}" >&2
    echo "refusing: with the event log unreadable, only a db of this node's certificate and image hashes can show that nothing else could have run" >&2
    exit 1
  fi
  if [ "$certs" = 0 ]; then
    echo "refusing: db does not hold this node's certificate" >&2
    exit 1
  fi
  echo "db holds this node's certificate and $hashes image hash(es), and nothing else: no other authority could have let code run."
}

# How many option ROMs (UEFI drivers the firmware loaded from a device: PCR 2,
# EV_EFI_BOOT_SERVICES_DRIVER) this boot measured; what sbctl --tpm-eventlog enrolls.
# Only a log that replays PCR 2 to the TPM's own value can say how many there were: a
# truncated one (see need_own_authority_only) shows none, whatever ran. Returns 1 then.
measured_oproms() {
  local yaml counted replayed actual
  yaml=$(tpm2_eventlog "$event_log" 2>/dev/null) || return 1
  read -r counted replayed < <(printf '%s\n' "$yaml" | awk '
    /^- EventNum:/ { pcr = "" }
    /^  PCRIndex:/ { pcr = $2 }
    /^  EventType:/ && pcr == "2" && $2 == "EV_EFI_BOOT_SERVICES_DRIVER" { n++ }
    /^pcrs:/ { inpcrs = 1; next }
    inpcrs && /^  [A-Za-z0-9_]+:/ { bank = $1; next }
    inpcrs && bank == "sha256:" && $1 == "2" { v = $3; sub(/^0x/, "", v); r = tolower(v) }
    END { print n + 0, (r == "" ? "-" : r) }
  ')
  actual=$(tr A-F a-f < /sys/class/tpm/tpm0/pcr-sha256/2 | tr -d ' \n')
  [ "$replayed" = "$actual" ] || return 1
  echo "$counted"
}

# How many TPM slots a leg's header holds.
tpm_tokens() {
  cryptsetup luksDump --dump-json-metadata "$1" \
    | jq '[.tokens[] | select(.type == "systemd-tpm2")] | length'
}

# How many of them are sealed to PCR 7. The install's is sealed to no PCR at all
# (install.nix): it opens for anything booted on this machine, and bind
# replaces it.
sealed_tokens() {
  cryptsetup luksDump --dump-json-metadata "$1" \
    | jq '[.tokens[] | select(.type == "systemd-tpm2") | select((."tpm2-pcrs" // []) | index(7))] | length'
}

# Whether a leg's TPM slot opens now: the unseal the next boot's initrd does, against
# this boot's PCR 7. Nothing is activated, and stdin is closed so it can never turn
# into a passphrase question. The token plugin is systemd's, and cryptsetup finds it
# only through the library path.
tpm_opens() {
  LD_LIBRARY_PATH=$token_plugins \
    cryptsetup open --test-passphrase --token-only --token-type systemd-tpm2 "$1" 2>&1 < /dev/null
}

# Whether the next boot is unattended. Returns: 0 every selected leg's TPM slot
# opens, 1 one does not or a leg is unbound, 3 can't tell (burned). A dead leg was
# skipped by select_devices rather than being fatal.
check_tpm() {
  if [ -e "$burn_marker" ]; then
    echo "BURNED: PCR 7 was burned this boot; the TPM binding cannot be checked. Reboot to clear; do not rebind." >&2
    return 3
  fi
  local d n err ok=0
  for d in "${selected[@]}"; do
    if ! n=$(tpm_tokens "$d"); then
      echo "FAILED: $d: its LUKS header can't be read" >&2
      ok=1
    elif [ "$n" = 0 ]; then
      echo "FAILED: $d has no TPM binding" >&2
      ok=1
    elif err=$(tpm_opens "$d"); then
      if [ "$(sealed_tokens "$d")" = "$n" ]; then
        echo "OK: $d"
      else
        # It opens, so the next boot is unattended, which is what this answers. But
        # it opens for anyone's boot of this machine.
        echo "OK: $d (NOT SEALED: its TPM slot is the install's, bound to no PCR. Bind once Secure Boot is enforcing)"
      fi
    else
      echo "FAILED: $d: its TPM slot does not open: ${err%%$'\n'*}" >&2
      ok=1
    fi
  done
  return "$ok"
}

# One new TPM slot on a leg, sealed to this boot's PCR 7. What authorises it is the
# recovery key when one came on stdin (never on a command line), and otherwise the
# leg's own TPM slot, which bind has checked opens now. With --wipe-slot the new
# slot is written first and the leg's other TPM slots are removed after it, so a
# failure loses nothing.
tpm_enroll() { # device [--wipe-slot=tpm2]
  if [ -n "$pass" ]; then
    printf %s "$pass" | systemd-cryptenroll --unlock-key-file=/dev/stdin \
      --tpm2-device=auto --tpm2-pcrs=7 "${@:2}" "$1"
  else
    systemd-cryptenroll --unlock-tpm2-device=auto \
      --tpm2-device=auto --tpm2-pcrs=7 "${@:2}" "$1" < /dev/null
  fi
}

case "${1:-}" in
  status)
    bootctl status --no-pager 2>/dev/null | grep -E 'Secure Boot|Setup Mode|Current Entry' || true
    echo "PCR 7: $(cat /sys/class/tpm/tpm0/pcr-sha256/7)"
    if [ -e "$burn_marker" ]; then
      echo "PCR 7 BURNED this boot (emergency recovery). Reboot to clear; do not rebind."
    fi
    select_devices
    for d in "${selected[@]}"; do
      echo "$d: $(tpm_tokens "$d" 2>/dev/null || echo unreadable) TPM slot(s), $(sealed_tokens "$d" 2>/dev/null || echo unreadable) sealed to PCR 7"
    done
    need_identity
    echo "identity OK"
    [ -f "$proof_file" ] && echo "sealed on: $(cat "$proof_file")"
    storage_status
    ;;
  enroll)
    if [ "$(efi_flag SetupMode)" != 1 ]; then
      echo "refusing: firmware is not in Setup Mode" >&2
      exit 1
    fi
    sbctl verify 2>&1 | grep -v 'is signed' | grep -v 'kernel-.*\.efi' || true
    # Option ROMs this boot measured go in db by hash, and nothing else. With Microsoft's
    # CA in db, a ROM it signed is logged in PCR 7 before our cert, and bind then refuses
    # (need_own_authority_only).
    if [ "$microsoft" = 1 ]; then
      enroll_with_microsoft
    # sbctl's --tpm-eventlog fails when the log holds no option ROM ("could not find any
    # OpROM entries"): firmware that loads none, or carries its NIC and NVMe drivers built
    # in, as OVH's Advance servers do. Then there is nothing to allow by hash, and the
    # machine's own keys are the whole db. An unreadable log can't say there are none.
    elif ! oproms=$(measured_oproms); then
      # Nothing to enroll by hash that can be named. The machine's own keys alone: an option
      # ROM the next boot needs is then refused, and the firmware goes back to Setup Mode at
      # the BIOS. A bind then needs db to hold nothing but ours (need_db_own_only), which
      # this keeps true.
      echo "The TPM event log does not replay PCR 2 to the TPM's value: it can't say which option ROMs ran. Enrolling this node's own keys and nothing else; if the next boot stops at the firmware, put it back in Setup Mode."
      sbctl enroll-keys
    elif [ "$oproms" = 0 ]; then
      echo "This boot measured no option ROM: enrolling this node's own keys and nothing else."
      sbctl enroll-keys
    else
      echo "This boot measured $oproms option ROM(s): enrolled by hash with the node's own keys."
      sbctl enroll-keys --tpm-eventlog
    fi
    echo "Now reboot, and unlock by hand once."
    ;;
  bind)
    shift
    replace=0
    want=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --replace) replace=1; shift ;;
        --device) want=$2; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
      esac
    done
    need_enforcing
    need_unburned
    need_own_authority_only
    need_identity
    select_devices "$want"
    # Every leg is looked at before any is touched, so a refusal changes nothing.
    # Bound means sealed to PCR 7. A slot the install made is not, and a plain bind
    # is what replaces it.
    if [ "$replace" != 1 ]; then
      for d in "${selected[@]}"; do
        if [ "$(sealed_tokens "$d")" != 0 ]; then
          echo "refusing: $d is already bound; use --replace, or --device for the other leg" >&2
          exit 1
        fi
      done
    fi
    # The recovery key, if one is given, comes on stdin, with or without a final
    # newline, and never on the command line. Without one, each leg's own TPM slot
    # has to open now: it is then what authorises the new slot. A leg with no slot
    # that opens (a new disk, a new TPM, a PCR 7 that changed) needs the key.
    pass=""
    # Not from a terminal: a person who gives no key means the TPM, and must not be
    # left at a read that prints nothing.
    if [ ! -t 0 ]; then IFS= read -r pass || true; fi
    if [ -z "$pass" ]; then
      for d in "${selected[@]}"; do
        if [ "$(tpm_tokens "$d")" = 0 ] || ! tpm_opens "$d" > /dev/null; then
          echo "refusing: no recovery key on stdin, and $d has no TPM slot that opens now: nothing here may authorise a new one" >&2
          exit 2
        fi
      done
    fi
    for d in "${selected[@]}"; do
      if [ "$replace" = 1 ]; then
        tpm_enroll "$d" --wipe-slot=tpm2
        # systemd-cryptenroll leaves a slot alone when its policy names the PCR 7 value
        # this boot has. One that still does not open (a replaced TPM, say) is worth
        # nothing, so it goes, and the leg gets a fresh one.
        if ! tpm_opens "$d" > /dev/null; then
          # Only with the key: without it the slot being wiped would be the one
          # thing that could authorise its replacement.
          if [ -z "$pass" ]; then
            echo "FAILED: $d: its TPM slot does not open after the bind; run it again with the recovery key" >&2
            exit 1
          fi
          systemd-cryptenroll --wipe-slot=tpm2 "$d"
          tpm_enroll "$d"
        fi
      elif [ "$(tpm_tokens "$d")" != 0 ]; then
        # Only the install's slot is there (a sealed one was refused above): the new
        # one first, then that one goes.
        tpm_enroll "$d" --wipe-slot=tpm2
      else
        tpm_enroll "$d"
      fi
    done
    unset pass
    # A leg left with a slot that is not sealed would pass the check below, which
    # asks only whether it opens.
    for d in "${selected[@]}"; do
      if [ "$(sealed_tokens "$d")" != "$(tpm_tokens "$d")" ]; then
        echo "FAILED: $d still has a TPM slot that is not sealed to PCR 7" >&2
        exit 1
      fi
    done
    check_tpm
    mkdir -p "$(dirname "$proof_file")"
    echo "$proof" > "$proof_file"
    # The audit's metrics say whether each leg is sealed to this PCR 7 (Pcr7Changed), and
    # they are only as new as its last run: rerun now, so the alert clears with the
    # rebind and not up to five minutes after it. The bind is done either way.
    if ! systemctl start "$audit_service"; then
      echo "warning: $audit_service did not run; its metrics catch up within five minutes" >&2
    fi
    echo "Bound (proof: $proof). Reboot and confirm it unlocks unattended."
    ;;
  check)
    select_devices
    check_tpm
    ;;
  # What the next boot's identity check will find.
  identity)
    need_identity
    echo "identity OK"
    ;;
  *)
    echo "usage: $tool status|enroll|bind [--replace] [--device DEV]|check|identity" >&2
    exit 2
    ;;
esac
