# A program on tty1: a monitor that keeps it, and (`once`) an interactive one that runs as
# root, on a machine where kmscon provides the other consoles.
{ pkgs, self, ... }:
let
  test =
    name: machine: testScript:
    pkgs.testers.runNixOSTest {
      inherit name testScript;
      nodes.machine = {
        imports = [
          self.nixosModules.console
          machine
        ];
        system.switch.enable = true;
      };
    };
in
{
  monitor = test "console-monitor" { nixosCommon.console.monitor = true; } ''
    def pid():
        return machine.succeed("systemctl show -P MainPID btop-console").strip()

    with subtest("btop has the console, without privileges"):
        machine.wait_for_unit("btop-console.service")
        machine.wait_until_succeeds("grep -qa 'cpu' /dev/vcs1", timeout=60)
        p = pid()
        assert machine.succeed(f"stat -c %u /proc/{p}").strip() != "0"
        machine.succeed(f"ls -l /proc/{p}/fd | grep -q /dev/tty1")
        machine.fail("systemctl is-active getty@tty1.service")

    with subtest("quitting it again and again brings it back"):
        for _ in range(8):
            old = pid()
            machine.succeed(f"kill {old}")
            machine.wait_until_succeeds(
                f"p=$(systemctl show -P MainPID btop-console); [ $p != 0 ] && [ $p != {old} ]", timeout=30
            )

    with subtest("a switch does not bring the login prompt back"):
        old = pid()
        machine.succeed("/run/current-system/bin/switch-to-configuration test")
        machine.succeed("systemctl start getty.target multi-user.target")
        machine.fail("systemctl is-active getty@tty1.service")
        assert pid() == old

    with subtest("the other consoles have a login prompt, and this one on request"):
        machine.succeed("chvt 2")
        machine.wait_for_unit("getty@tty2.service")
        machine.succeed("systemctl start getty@tty1.service")
        machine.wait_until_fails("systemctl is-active btop-console.service", timeout=30)
        machine.succeed("systemctl is-active getty@tty1.service")
  '';

  once =
    test "console-once"
      {
        services.kmscon.enable = true;
        nixosCommon.console = {
          enable = true;
          name = "ask";
          root = true;
          once = true;
          stderr = "tty";
          quietKernel = true;
          path = [ pkgs.hello ];
          command = [
            (pkgs.writeShellScript "ask" ''
              echo run >>/root/runs
              [ -t 0 ] && [ -t 1 ] && [ -t 2 ] || echo "not a terminal" >>/root/runs
              hello
              echo "Say 100% \$HOME:" >&2
              read -r answer
              echo "$1 $answer $(id -u) $LANG" >/root/answer
              echo finished
            '').outPath
            "a b %h $HOME"
          ];
        };
      }
      ''
        def screen():
            return machine.succeed("fold -w $(stty -F /dev/tty1 size | cut -d' ' -f2) /dev/vcs1")

        with subtest("a root program can ask, and its arguments arrive as written"):
            machine.wait_until_succeeds("grep -qa 'Say 100%' /dev/vcs1", timeout=60)
            assert "Hello, world!" in screen()
            machine.succeed("systemctl list-units --all --plain 'kmsconvt@tty1*' | (! grep -w running)")
            machine.succeed("[ $(cut -f1 /proc/sys/kernel/printk) = 1 ]")
            machine.send_chars("yes\n")
            machine.wait_until_succeeds("test -s /root/answer", timeout=30)
            answer = machine.succeed("cat /root/answer").strip()
            assert answer == "a b %h $HOME yes 0 en_US.UTF-8", answer

        with subtest("it runs once, and what it printed stays"):
            machine.wait_until_succeeds("grep -qa finished /dev/vcs1", timeout=30)
            # Not only the count of runs: a second one would wait a few seconds before it starts.
            run = machine.succeed("systemctl show -P InvocationID ask")
            machine.succeed("/run/current-system/bin/switch-to-configuration test")
            machine.succeed("systemctl start getty.target multi-user.target")
            machine.wait_until_succeeds("systemctl list-jobs | grep -q 'No jobs'", timeout=30)
            assert machine.succeed("systemctl show -P InvocationID ask") == run
            assert machine.succeed("cat /root/runs").strip() == "run"
            assert "finished" in screen()

        with subtest("kmscon still has the others"):
            machine.succeed("chvt 2")
            machine.wait_for_unit("kmsconvt@tty2.service")
      '';
}
