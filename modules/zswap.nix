# Gone: NixOS has boot.zswap. This says so to a configuration that still sets ours.
{ lib, ... }:
{
  imports = [
    (lib.mkRemovedOptionModule [ "nixosCommon" "zswap" ] ''
      Use NixOS' own boot.zswap. To keep the old defaults, set boot.zswap.maxPoolPercent = 20 and
      boot.kernel.sysctl."vm.swappiness" = 100. `shrinker` is shrinkerEnabled there.
    '')
  ];
}
