# What the kernel really does with the parameters: it ignores one it cannot satisfy, and
# only /sys says so.
{
  pkgs,
  self,
  compressors,
  kernelPackages,
  ...
}:
pkgs.testers.runNixOSTest {
  name = "zswap-${kernelPackages.kernel.version}";
  nodes = pkgs.lib.genAttrs compressors (compressor: {
    imports = [ self.nixosModules.zswap ];
    boot = { inherit kernelPackages; };
    virtualisation.emptyDiskImages = [ 256 ];
    swapDevices = pkgs.lib.mkOverride 5 [
      {
        device = "/dev/vdb";
        randomEncryption.enable = true;
      }
    ];
    nixosCommon.zswap = {
      enable = true;
      inherit compressor;
      maxPoolPercent = 35;
    };
    specialisation.changed.configuration.nixosCommon.zswap = {
      maxPoolPercent = pkgs.lib.mkForce 45;
      shrinker = false;
    };
  });
  testScript = ''
    start_all()
    for node in machines:
        compressor = node.name
        node.wait_for_unit("multi-user.target")
        node.wait_for_unit("swap.target")
        def param(name):
            return node.succeed(f"cat /sys/module/zswap/parameters/{name}").strip()
        t.assertEqual(param("enabled"), "Y")
        t.assertEqual(param("compressor"), compressor)
        t.assertEqual(param("max_pool_percent"), "35")
        t.assertEqual(param("shrinker_enabled"), "Y")
        t.assertEqual(node.succeed("sysctl -n vm.swappiness").strip(), "100")
        t.assertNotEqual(node.succeed("swapon --show --noheadings").strip(), "")
        # The kernel names a parameter it does not know.
        node.fail("journalctl -k | grep -i 'unknown.*zswap'")

        # A switch applies new values, with no reboot.
        node.succeed("/run/current-system/specialisation/changed/bin/switch-to-configuration test")
        t.assertEqual(param("max_pool_percent"), "45")
        t.assertEqual(param("shrinker_enabled"), "N")
        t.assertEqual(param("compressor"), compressor)
        t.assertEqual(param("enabled"), "Y")
  '';
}
