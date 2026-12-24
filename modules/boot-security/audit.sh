# Whether this machine's next boot will unlock, and whether its disks are what they should be,
# as metrics for node_exporter's textfile collector.
#
# Anything that can't be read counts as bad. This feeds an alert, and an audit that reads
# nothing must not report a clean machine.
#
# Set above this line by default.nix: esps, devices, identity_path, identity_hash,
# burn_marker, proof_file, and the functions storage_audit and extra_audit.
# @prefix@ becomes names.metricPrefix.
set -u
m=/var/lib/prometheus-node-exporter-text
mkdir -p "$m"
{
  storage_audit
  for e in "${esps[@]}"; do
    mountpoint -q "$e" && r=1 || r=0
    echo "@prefix@_esp_mounted{esp=\"$e\"} $r"
  done
  extra_audit
  # What the next boot depends on, while there is still time to fix it: a node whose
  # identity secret went missing halts at its next boot, on every generation, and a leg
  # with no TPM binding holds that boot at the prompt. Nothing else notices either
  # before the reboot. A leg that is absent is the DEGRADED pool's alert, not this one.
  f=$identity_path
  if [ -f "$f" ] && [ ! -L "$f" ] \
    && [ "$(sha256sum < "$f" | cut -d' ' -f1)" = "$identity_hash" ]; then
    r=1
  else
    r=0
  fi
  echo "@prefix@_volume_identity_ok $r"
  # Whether each leg is sealed to the PCR 7 this boot has. The seal itself is the
  # record: a slot boot-seal binds holds the TPM policy it was sealed under
  # (`tpm2-policy-hash`), and for a policy on PCR 7 alone that digest is
  #   SHA-256(32 zero bytes || TPM_CC_PolicyPCR || one sha256 selection of PCR 7
  #           || SHA-256(PCR 7's value))
  # so working it out from the value the TPM holds now and comparing says whether the
  # TPM would open the leg, without asking it. Read from the header, it is per leg,
  # right after a --replace, there on nodes bound before this check existed, and gone
  # with the header on a reinstall. Nothing in a normal boot extends PCR 7 once the
  # firmware hands over (root could, and that reads as a mismatch, as it should), so
  # the value now is the one this boot started with. Except after emergency mode's
  # burn: that boot says so and reports no match at all, since the value the firmware
  # left is no longer there to compare.
  if [ -e "$burn_marker" ]; then burned=1; else burned=0; fi
  echo "@prefix@_boot_pcr7_burned $burned"
  policy=""
  if pcr7=$(tr -dc 0-9A-Fa-f 2>/dev/null < /sys/class/tpm/tpm0/pcr-sha256/7) && [ "${#pcr7}" = 64 ]; then
    pcr7=$(printf %s "$pcr7" | tr a-f A-F)
    digest=$(printf %s "$pcr7" | basenc --base16 -d | sha256sum | cut -d' ' -f1)
    policy=$(printf '%064d0000017F00000001000B03800000%s' 0 "$digest" | tr a-f A-F \
      | basenc --base16 -d | sha256sum | cut -d' ' -f1)
  fi
  for d in "${devices[@]}"; do
    if [ -e "$d" ] && meta=$(cryptsetup luksDump --dump-json-metadata "$d" 2>/dev/null) \
      && n=$(printf '%s' "$meta" | jq '[.tokens[] | select(.type == "systemd-tpm2")] | length') && [ -n "$n" ]; then
      echo "@prefix@_boot_tpm_tokens{device=\"$d\"} $n"
      # A TPM slot the install made and `boot-seal bind` has not replaced: bound
      # to no PCR 7, so it opens for whatever is booted on this machine.
      u=$(printf '%s' "$meta" | jq '[.tokens[] | select(.type == "systemd-tpm2") | select((."tpm2-pcrs" // []) | index(7) | not)] | length')
      echo "@prefix@_boot_tpm_unsealed_tokens{device=\"$d\"} ${u:-1}"
      # Only for a leg that is sealed at all: one that is not is TpmBindingMissing's or
      # TpmBindingUnsealed's. A slot whose policy holds anything besides PCR 7 in the
      # sha256 bank is none that bind makes, and counts as not matching; so does a PCR 7
      # that could not be read.
      sealed=$(printf '%s' "$meta" | jq '[.tokens[] | select(.type == "systemd-tpm2") | select((."tpm2-pcrs" // []) | index(7))] | length')
      if [ "$burned" = 0 ] && [ "${sealed:-0}" != 0 ]; then
        matched=$(printf '%s' "$meta" | jq --arg p "$policy" '[.tokens[] | select(.type == "systemd-tpm2")
          | select(."tpm2-pcrs" == [7] and (."tpm2-pcr-bank" // "sha256") == "sha256"
            and (."tpm2-pin" // false) == false and (."tpm2_pcrlock" // false) == false
            and ((."tpm2_pubkey_pcrs" // []) | length) == 0
            and $p != "" and ."tpm2-policy-hash" == $p)] | length')
        [ "${matched:-0}" != 0 ] && r=1 || r=0
        echo "@prefix@_boot_seal_pcr7_match{device=\"$d\"} $r"
      fi
    elif [ -e "$d" ]; then
      # A leg that is there and whose header cannot be read shows neither a binding nor
      # a seal to this PCR 7, so it reports neither: left out, it would read as fine.
      echo "@prefix@_boot_tpm_tokens{device=\"$d\"} 0"
      echo "@prefix@_boot_seal_pcr7_match{device=\"$d\"} 0"
    fi
  done
  # Which check the last bind took (boot-seal need_own_authority_only).
  if [ -f "$proof_file" ]; then
    echo "@prefix@_boot_seal_proof{proof=\"$(tr -dc a-z- < "$proof_file")\"} 1"
  fi
} > "$m/boot_audit.prom.tmp"
mv "$m/boot_audit.prom.tmp" "$m/boot_audit.prom"
