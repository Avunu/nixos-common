# One machine announces itself, one only listens.
{ pkgs, self, ... }:
pkgs.testers.runNixOSTest {
  name = "mdns";
  nodes = {
    announces = {
      imports = [ self.nixosModules.mdns ];
      nixosCommon.mdns = {
        enable = true;
        publish = true;
        interfaces = [ "eth1" ];
      };
    };
    listens = {
      imports = [ self.nixosModules.mdns ];
      nixosCommon.mdns.enable = true;
    };
  };
  testScript = ''
    start_all()
    for m in (announces, listens):
        m.wait_for_unit("avahi-daemon.service")
        m.wait_for_unit("network.target")
    listens.wait_until_succeeds("getent hosts announces.local", timeout=60)
    listens.succeed("ping -c1 announces.local")
    # The other way, only once the first has shown the network works.
    announces.fail("timeout 15 getent hosts listens.local")
    # Not on the test framework's own network, eth0.
    announces.succeed("journalctl -u avahi-daemon | grep 'Joining mDNS multicast group on interface eth1'")
    announces.fail("journalctl -u avahi-daemon | grep 'Joining mDNS multicast group on interface eth0'")
  '';
}
