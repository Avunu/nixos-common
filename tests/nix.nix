# The `nix` module's daemon, running: Determinate's reads the settings NixOS generates, and
# builds and collects garbage without a network. tests/eval.nix has the rest.
{ pkgs, self, ... }:
pkgs.testers.runNixOSTest {
  name = "nixos-common-nix";
  nodes.machine = {
    imports = [ self.nixosModules.nix ];
    nixosCommon.nix = {
      enable = true;
      background = true;
      memoryHigh = "80%";
      pinNixpkgs = "none";
    };
    # Nothing to ask for substitutes here.
    nix.settings.substituters = pkgs.lib.mkForce [ ];
    users.users.someone.isNormalUser = true;
    virtualisation = {
      writableStore = true;
      additionalPaths = [ pkgs.pkgsStatic.busybox ];
    };
    environment.etc."built.nix".text = ''
      derivation {
        name = "built";
        system = "${pkgs.stdenv.hostPlatform.system}";
        builder = "''${builtins.storePath "${pkgs.pkgsStatic.busybox}"}/bin/sh";
        args = [ "-c" "''${builtins.storePath "${pkgs.pkgsStatic.busybox}"}/bin/sleep 5; echo built > $out" ];
      }
    '';
  };
  testScript = ''
    import json

    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("nix-daemon.service")

    with subtest("Determinate's Nix, client and daemon"):
        assert "Determinate Nix" in machine.succeed("nix --version")
        machine.succeed("systemctl show -p ExecStart nix-daemon | grep determinate-nixd")

    with subtest("it reads what NixOS generates"):
        config = json.loads(machine.succeed("nix config show --json"))
        got = {name: config[name]["value"] for name in ("use-cgroups", "eval-cores", "auto-optimise-store")}
        assert got == {"use-cgroups": True, "eval-cores": 2, "auto-optimise-store": False}, got
        assert "https://nix-community.cachix.org?priority=41" in config["substituters"]["value"], config["substituters"]

    with subtest("a user's build runs inside the daemon's cgroup, which is bounded"):
        machine.succeed("su - someone -c 'nix-build --no-out-link /etc/built.nix > /tmp/out 2>/tmp/log' >&2 &")
        # The builder, by its program: in a cgroup below the daemon's unit and not in it.
        machine.wait_until_succeeds(
            "grep -rlx \"$(pgrep -nx sleep)\" /sys/fs/cgroup/system.slice/nix-daemon.service --include=cgroup.procs"
            " | grep 'nix-daemon.service/.*nix-build'",
            timeout=30,
        )
        machine.wait_until_succeeds("test -s /tmp/out", timeout=30)
        out = machine.succeed("cat /tmp/out").strip()
        assert machine.succeed("systemctl show -p MemoryHigh --value nix-daemon").strip() != "infinity"

    with subtest("the weekly collection takes what nothing uses"):
        machine.succeed("systemctl start nix-gc.service")
        machine.fail(f"test -e {out}")

    with subtest("the daemon comes back"):
        machine.succeed("systemctl restart nix-daemon.service")
        machine.succeed("su - someone -c 'nix-build --no-out-link /etc/built.nix'")
  '';
}
