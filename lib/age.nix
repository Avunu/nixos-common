# An age identity only this machine's TPM opens, and the `age` that reads it.
#
#   bin/age      age. An identity file whose name ends in `.cred` is a post-quantum
#                identity sealed by this machine's TPM: the wrapper opens it with
#                `systemd-creds decrypt` and hands it to age through a pipe, so its
#                plaintext is never a file. Any other identity goes to age as it is.
#   bin/<tool>   `new <path.cred>`: a new `age-keygen -pq` identity (ML-KEM-768 + X25519),
#                sealed at <path.cred>; prints its `age1pq1` recipient.
#                `seal <path.cred>`: the same for the identity on stdin.
#                `recipient <path.cred>`: the recipient of a sealed one.
#
# The seal is `systemd-creds encrypt --with-key=tpm2`: AES-256-GCM under a key the TPM
# derives and releases only on this machine, so the file is useless anywhere else and holds
# nothing a quantum computer could open. Not `host+tpm2`: an install seals it in the
# installer, whose host key is gone with the installer. Bound to no PCR: PCR 7 moves when the
# machine enrolls its own Secure Boot keys after the install, and at firmware updates, and a
# bound identity would stop decrypting at each. Root on the running machine can open it.
#
# The text of both scripts is in what a machine boots: nixos-cluster-orchestration takes any
# change to it for a new boot stack, which its nodes hold until one has rebooted.
{
  pkgs,
  systemd ? pkgs.systemd,
  # Embedded in the credential and checked when it is opened, so that one sealed for something
  # else is not taken for an identity. Changing it strands every identity already sealed.
  credential ? "age-identity",
  tool ? "age-identity",
  name ? "sealed-age",
  # For the mutant that proves the test sees a PCR binding; nothing else sets it.
  pcrs ? "",
}:
let
  inherit (pkgs) age;
  creds = "${systemd}/bin/systemd-creds";
  wrapper = pkgs.writeShellScriptBin "age" ''
    # age, for a node: an identity named *.cred is opened by the TPM (lib/age.nix)
    # and reaches age on its stdin, through a pipe. The ciphertext is then a file,
    # as agenix gives it; one sealed identity at a time.
    args=()
    cred=
    while [ $# -gt 0 ]; do
      case "$1" in
        -i | --identity | --identity=*)
          if [ "$1" = "''${1#--identity=}" ]; then
            [ $# -ge 2 ] || break
            f=$2
            n=2
          else
            f=''${1#--identity=}
            n=1
          fi
          if [[ $f == *.cred ]]; then
            if [ -n "$cred" ]; then
              echo "age: error: one sealed identity (*.cred) at a time" >&2
              exit 1
            fi
            cred=$f
            args+=(-i -)
            shift "$n"
            continue
          fi
          ;;
        --)
          args+=("$@")
          break
          ;;
      esac
      args+=("$1")
      shift
    done
    if [ -z "$cred" ]; then
      exec ${age}/bin/age "''${args[@]}"
    fi
    ${creds} decrypt --name=${credential} "$cred" - | ${age}/bin/age "''${args[@]}"
  '';
  identity = pkgs.writeShellScriptBin tool ''
    set -euo pipefail
    usage() {
      echo "usage: ${tool} new <path.cred> | seal <path.cred> | recipient <path.cred>" >&2
      exit 2
    }
    [ $# -eq 2 ] || usage
    cred=$2
    [[ $cred == *.cred ]] || { echo "${tool}: $cred: a sealed identity's name ends in .cred (the node's age opens it by that)" >&2; exit 2; }
    recipient() {
      ${creds} decrypt --name=${credential} "$1" - | ${age}/bin/age-keygen -y
    }
    seal() {
      # The identity is read from stdin and goes nowhere but the TPM-sealed file.
      umask 077
      mkdir -p "$(dirname "$cred")"
      tmp=$(mktemp "$cred.XXXXXX")
      trap 'rm -f "$tmp"' EXIT
      ${creds} encrypt --name=${credential} --with-key=tpm2 \
        --tpm2-pcrs=${pcrs} --tpm2-public-key-pcrs= - "$tmp"
      chmod 0400 "$tmp"
      # It opens, here, before it takes the name.
      r=$(recipient "$tmp")
      case "$r" in age1*) ;; *) echo "${tool}: what was sealed is not an age identity" >&2; exit 1 ;; esac
      mv -f "$tmp" "$cred"
      trap - EXIT
      echo "$r"
    }
    case "$1" in
      new)
        if [ -e "$cred" ]; then
          echo "${tool}: $cred exists: a node's identity is never overwritten" >&2
          exit 1
        fi
        ${age}/bin/age-keygen -pq 2>/dev/null | seal
        ;;
      seal) seal ;;
      recipient) recipient "$cred" ;;
      *) usage ;;
    esac
  '';
in
pkgs.symlinkJoin {
  inherit name;
  paths = [
    wrapper
    identity
  ];
  passthru = {
    # The command alone, for a PATH that has an age of its own.
    tool = identity;
  };
  meta.mainProgram = "age";
}
