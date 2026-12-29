# system-upgrade's decisions, with a real Nix and real flakes. Only the rebuild is a stand-in:
# it logs its calls, fails when told to, and moves the profile as the real one would.
{ pkgs, self, ... }:
let
  fakeRebuild = pkgs.writeShellScriptBin "nixos-rebuild" ''
    echo "$1 $3" >> /tmp/calls
    [ ! -e /tmp/fail-$1 ] || { echo "told to fail: $1" >&2; exit 1; }
    if [ "$1" != build ]; then
      n=$(${pkgs.coreutils}/bin/date +%s%N)
      mkdir -p /tmp/systems/$n
      ln -sfn /tmp/systems/$n /nix/var/nix/profiles/system
    fi
  '';
  common =
    { lib, ... }:
    {
      imports = [ self.nixosModules.upgrade ];
      environment.systemPackages = [ pkgs.gitMinimal ];
      nix.settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        flake-registry = "";
        substituters = lib.mkForce [ ];
      };
      system.build.nixos-rebuild = lib.mkForce fakeRebuild;
      nixosCommon.upgrade.enable = true;
      users.users.alice = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
      };
      security.sudo.wheelNeedsPassword = false;
      # Only when the test asks.
      systemd.timers.system-upgrade.wantedBy = lib.mkForce [ ];
    };
in
pkgs.testers.runNixOSTest {
  name = "upgrade";
  nodes = {
    local = common;
    remote = {
      imports = [ common ];
      nixosCommon.upgrade = {
        flake = "git+file:///srv/repo?ref=stable#box";
        action = "boot";
        switchWrapper = [
          "${pkgs.writeShellScript "gate" ''
            echo "gate" >> /tmp/calls
            [ ! -e /tmp/gate-closed ] || exit 75
            exec "$@"
          ''}"
        ];
        conditions.minAvailableMemoryPercent = 1;
      };
    };
    starved = {
      imports = [ common ];
      nixosCommon.upgrade.conditions.minAvailableMemoryPercent = 100;
    };
    # No NetworkManager, as on a host with systemd-networkd: the run is not refused for it.
    unmanaged =
      { lib, ... }:
      {
        imports = [ common ];
        nixosCommon.upgrade.conditions.skipOnMetered = true;
        # Only the condition is under test, not the rebuild.
        systemd.services.system-upgrade.serviceConfig.ExecStart = lib.mkForce "${pkgs.coreutils}/bin/true";
      };
  };

  testScript = ''
    start_all()

    def calls(m):
        out = m.succeed("cat /tmp/calls 2>/dev/null || true; rm -f /tmp/calls").strip()
        return [line.split(" ")[0] for line in out.splitlines()]

    with subtest("local: the lock moves, and it rebuilds"):
        local.wait_for_unit("multi-user.target")
        local.succeed(
            "mkdir -p /srv/dep /etc/nixos",
            "echo '{ outputs = _: { v = 1; }; }' > /srv/dep/flake.nix",
            "echo '{ inputs.dep.url = \"path:/srv/dep\"; outputs = _: { }; }' > /etc/nixos/flake.nix",
        )
        local.succeed("su alice -c system-upgrade")
        t.assertEqual(calls(local), ["build", "switch"])

    with subtest("local: nothing moved, nothing to do"):
        t.assertIn("nothing to do", local.succeed("system-upgrade 2>&1"))
        t.assertEqual(calls(local), [])

    with subtest("local: a failed build is retried, although the lock moved already"):
        local.succeed("sed -i 's/v = 1/v = 2/' /srv/dep/flake.nix", "touch /tmp/fail-build")
        local.fail("system-upgrade")
        t.assertEqual(calls(local), ["build"])
        local.succeed("rm /tmp/fail-build", "system-upgrade")
        t.assertEqual(calls(local), ["build", "switch"])

    with subtest("local: so is a failed switch"):
        local.succeed("sed -i 's/v = 2/v = 3/' /srv/dep/flake.nix", "touch /tmp/fail-switch")
        local.fail("system-upgrade")
        calls(local)
        local.succeed("rm /tmp/fail-switch", "system-upgrade")
        t.assertEqual(calls(local), ["build", "switch"])

    with subtest("local: a rollback stays until an input moves"):
        local.succeed("mkdir -p /tmp/systems/old", "ln -sfn /tmp/systems/old /nix/var/nix/profiles/system")
        local.succeed("system-upgrade")
        t.assertEqual(calls(local), [])

    with subtest("--force, and a second run while one is going"):
        local.succeed("system-upgrade --force")
        t.assertEqual(calls(local), ["build", "switch"])
        local.succeed("flock /var/lib/system-upgrade/lock sleep 1000 >&2 & sleep 1")
        t.assertEqual(local.execute("system-upgrade")[0], 75)
        local.succeed("pkill -x sleep")
        t.assertEqual(local.execute("system-upgrade --nonsense")[0], 2)

    with subtest("remote: rebuilds the branch the reference names, pinned to its revision"):
        remote.wait_for_unit("multi-user.target")
        git = "git -C /srv/repo -c user.name=t -c user.email=t@example.invalid"
        remote.succeed(
            "mkdir -p /srv/repo && git -C /srv/repo init -q -b stable",
            "echo '{ outputs = _: { }; }' > /srv/repo/flake.nix",
            f"{git} add . && {git} commit -qm one",
        )
        # Ahead of `stable`, and not to be built.
        remote.succeed(f"{git} checkout -qb next && {git} commit -q --allow-empty -m next && {git} checkout -q stable")
        remote.succeed("systemctl start system-upgrade.service")
        rev = remote.succeed(f"{git} rev-parse stable").strip()
        ran = remote.succeed("cat /tmp/calls")
        t.assertIn(rev, ran)
        t.assertIn("#box", ran)
        t.assertEqual(calls(remote), ["build", "gate", "boot"])
        remote.succeed("system-upgrade")
        t.assertEqual(calls(remote), [])

    with subtest("remote: a closed gate leaves the upgrade due"):
        remote.succeed(f"{git} commit -q --allow-empty -m two", "touch /tmp/gate-closed")
        remote.fail("system-upgrade")
        t.assertEqual(calls(remote), ["build", "gate"])
        remote.succeed("rm /tmp/gate-closed", "system-upgrade")
        t.assertEqual(calls(remote), ["build", "gate", "boot"])

    with subtest("remote: a hand-built generation is replaced"):
        remote.succeed("mkdir -p /tmp/systems/mine", "ln -sfn /tmp/systems/mine /nix/var/nix/profiles/system")
        remote.succeed("system-upgrade")
        t.assertEqual(calls(remote), ["build", "gate", "boot"])

    with subtest("a timed run is skipped, not failed, when memory is short"):
        starved.wait_for_unit("multi-user.target")
        starved.succeed("systemctl start system-upgrade.service")
        starved.succeed("journalctl -u system-upgrade | grep 'skipping this upgrade'")
        starved.fail("systemctl is-failed system-upgrade")
        t.assertEqual(calls(starved), [])

    with subtest("without NetworkManager, metered is not asked, and the run goes ahead"):
        unmanaged.wait_for_unit("multi-user.target")
        unmanaged.succeed("systemctl start system-upgrade.service")
        unmanaged.succeed("journalctl -u system-upgrade | grep 'Not on NetworkManager'")
        unmanaged.fail("systemctl is-failed system-upgrade")
  '';
}
