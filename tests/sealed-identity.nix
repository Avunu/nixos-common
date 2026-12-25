# A secret's way to a machine whose identity its TPM sealed: nothing decrypts before there is an
# identity; then at activation, at boot, and after PCR 7 has moved; and on no other TPM.
#
# The key and the secret are made by a build, so no key is in the repository. The key is an
# output the machines' systems never refer to.
{
  pkgs,
  self,
  mutant ? "",
  # The PCRs the identity is sealed to: the mutant's, a machine's is none.
  pcrs ? "",
  ...
}:
let
  value = "CANARY-sealed-identity";
  made =
    pkgs.runCommand "sealed-identity-fixture"
      {
        outputs = [
          "out"
          "key"
        ];
        nativeBuildInputs = [ pkgs.age ];
      }
      ''
        age-keygen -pq > $key 2>/dev/null
        mkdir $out
        age-keygen -y $key > $out/recipient
        printf %s ${value} | age -R $out/recipient -o $out/secret.age
        grep -q mlkem768x25519 $out/secret.age
      '';
  machine =
    { config, ... }:
    {
      imports = [ self.nixosModules.sealedIdentity ];
      virtualisation.tpm.enable = true;
      nixosCommon.sealedIdentity.enable = true;
      age.secrets.canary.file = "${made}/secret.age";
      # For the test's own `age -d` on the same file.
      environment.etc."canary.age".source = config.age.secrets.canary.file;
    };
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  let
    cfg = nodes.good;
    seal = import ../lib/age.nix {
      inherit pkgs pcrs;
      systemd = cfg.systemd.package;
    };
  in
  {
    name = "sealed-identity";
    nodes = {
      good = machine;
      other = machine;
    };
    testScript = ''
      MUTANT = "${mutant}"
      ${builtins.readFile ./boot/control.py}

      VALUE = "${value}"
      SECRET = "${cfg.age.secrets.canary.path}"
      IDENTITY = "${cfg.nixosCommon.sealedIdentity.path}"
      DECRYPT = f"${cfg.age.ageBin} -d -i {IDENTITY} /etc/canary.age"


      def main():
          good.start()
          good.wait_for_unit("multi-user.target")
          control("nothing-decrypts-without-an-identity", good.execute(f"test -e {SECRET}")[0] != 0)

          with subtest("sealed by the TPM, and in the clear on no disk"):
              good.copy_from_host("${made.key}", "/run/key")
              made = good.succeed(f"${seal.tool}/bin/age-identity seal {IDENTITY} < /run/key && rm /run/key").strip()
              again = good.succeed(f"age-identity recipient {IDENTITY}").strip()
              want = good.succeed("cat ${made}/recipient").strip()
              mode = good.succeed(f"stat -c %a:%U {IDENTITY}").strip()
              clear = good.succeed("grep -rlsF AGE-SECRET-KEY-PQ- /var /etc /root /home || true").split()
              control(
                  "sealed-on-the-tpm",
                  want.startswith("age1pq1") and made == again == want and mode == "400:root" and clear == [],
                  f"sealed {made}, opened {again}, want {want}; {mode}; in the clear in {clear}",
              )
              rc, out = good.execute(f"age-identity new {IDENTITY} 2>&1")
              control("never-overwritten", rc != 0 and "never overwritten" in out, out)
              fresh = good.succeed("age-identity new /root/fresh.cred").strip()
              control("a-new-one-is-its-own", fresh.startswith("age1pq1") and fresh != want, fresh)
              good.succeed("systemd-creds encrypt --with-key=tpm2 --name=something-else /etc/hostname /root/else.cred")
              rc, out = good.execute("age-identity recipient /root/else.cred 2>&1")
              control("another-credential-is-not-an-identity", rc != 0, out)

          with subtest("decrypts at activation, and at boot"):
              good.succeed("/run/current-system/activate")
              got = good.execute(f"cat {SECRET}")[1]
              control("decrypts-at-activation", got == VALUE, got)
              good.shutdown()
              good.start()
              good.wait_for_unit("multi-user.target")
              got = good.execute(f"cat {SECRET}")[1]
              control("decrypts-at-boot", got == VALUE, got)

          with subtest("bound to no PCR: enrolling Secure Boot keys, or a firmware update, does not strand it"):
              before = good.succeed(DECRYPT)
              good.succeed(f"TPM2TOOLS_TCTI=device:/dev/tpmrm0 ${pkgs.tpm2-tools}/bin/tpm2_pcrextend 7:sha256={'ab' * 32}")
              rc, after = good.execute(f"{DECRYPT} 2>&1")
              control("bound-to-no-pcr", before == VALUE and rc == 0 and after == VALUE, f"{before!r}; rc {rc}, {after!r}")
          good.succeed(f"install -m 0644 {IDENTITY} /tmp/identity.cred")
          good.copy_from_machine("/tmp/identity.cred")
          good.shutdown()

          with subtest("another TPM opens nothing"):
              other.start()
              other.wait_for_unit("multi-user.target")
              other.copy_from_host(str(good.out_dir / "identity.cred"), IDENTITY)
              rc, out = other.execute(f"{DECRYPT} 2>&1")
              control("opens-on-its-tpm-only", rc != 0 and VALUE not in out, f"rc {rc}: {out!r}")
              other.succeed("/run/current-system/activate || true")
              control("another-tpm-gets-no-secret", other.execute(f"test -e {SECRET}")[0] != 0)


      run_main(main)
    '';
  }
)
